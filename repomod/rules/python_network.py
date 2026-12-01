from __future__ import annotations

import ast
import re
from pathlib import Path

from repomod.types import Finding, Repository, Rule, TagPredicate, operational, violation

_RULE = "python-network-tests"
_MARKER = "pytest.mark.enable_network"
_SKIPPED_DIRECTORIES = frozenset({
    ".git",
    ".mypy_cache",
    ".nox",
    ".pytest_cache",
    ".ruff_cache",
    ".tox",
    ".venv",
    ".work",
    "__pycache__",
    "build",
    "dist",
    "fixtures",
    "node_modules",
    "site-packages",
    "target",
    "third_party",
    "vendor",
    "venv",
})
_SOCKET_CALLS = frozenset({
    "create_connection",
    "create_server",
    "fromfd",
    "getaddrinfo",
    "getfqdn",
    "gethostbyaddr",
    "gethostbyname",
    "gethostbyname_ex",
    "gethostname",
    "getnameinfo",
    "getservbyname",
    "getservbyport",
    "if_indextoname",
    "if_nameindex",
    "if_nametoindex",
    "sethostname",
    "socket",
    "socketpair",
})
_URLLIB_CALLS = frozenset({
    "request.build_opener",
    "request.install_opener",
    "request.urlopen",
    "request.urlretrieve",
    "urlopen",
    "urlretrieve",
})
_ANY_CALL_ROOTS = frozenset({"requests", "httpx"})
_STANDARD_LIBRARY = re.compile(r"python3\.[0-9]+")
type TestFunction = ast.FunctionDef | ast.AsyncFunctionDef


def _comment_text(line: str) -> str:
    quote = ""
    escaped = False
    for index, character in enumerate(line):
        if quote == '"' and character == "\\" and not escaped:
            escaped = True
            continue
        if quote and character == quote and not escaped:
            quote = ""
        elif not quote and character in {'"', "'"}:
            quote = character
        elif not quote and character == "#":
            return line[index + 1 :].strip()
        escaped = False
    return ""


def _has_reason(lines: list[str], lineno: int) -> bool:
    if _comment_text(lines[lineno - 1]):
        return True
    index = lineno - 2
    while index >= 0:
        stripped = lines[index].strip()
        if not stripped.startswith("#"):
            return False
        if stripped.lstrip("#").strip():
            return True
        index -= 1
    return False


def _dotted(node: ast.expr) -> str | None:
    if isinstance(node, ast.Name):
        return node.id
    if isinstance(node, ast.Attribute):
        value = _dotted(node.value)
        return f"{value}.{node.attr}" if value is not None else None
    return None


def _resolve(name: str, imports: dict[str, str]) -> str:
    root, separator, rest = name.partition(".")
    target = imports.get(root)
    if target is None:
        return name
    return f"{target}{separator}{rest}" if separator else target


def _add_import(node: ast.Import | ast.ImportFrom, imports: dict[str, str]) -> None:
    if isinstance(node, ast.Import):
        for alias in node.names:
            bound = alias.asname or alias.name.partition(".")[0]
            imports[bound] = alias.name if alias.asname is not None else alias.name.partition(".")[0]
    elif node.module is not None and not node.level:
        for alias in node.names:
            if alias.name != "*":
                imports[alias.asname or alias.name] = f"{node.module}.{alias.name}"


def _collect_imports(nodes: list[ast.stmt], imports: dict[str, str]) -> None:
    for node in nodes:
        for child in ast.walk(node):
            if isinstance(child, ast.Import | ast.ImportFrom):
                _add_import(child, imports)


def _module_imports(tree: ast.Module) -> dict[str, str]:
    imports: dict[str, str] = {}
    for node in tree.body:
        if isinstance(node, ast.Import | ast.ImportFrom):
            _add_import(node, imports)
    return imports


def _is_marker(node: ast.expr, imports: dict[str, str]) -> bool:
    target = node.func if isinstance(node, ast.Call) else node
    dotted = _dotted(target)
    return dotted is not None and _resolve(dotted, imports) == _MARKER


def _marker_values(node: ast.stmt) -> list[ast.expr]:
    value = node.value if isinstance(node, ast.Assign | ast.AnnAssign) else None
    if value is None:
        return []
    if isinstance(value, ast.List | ast.Tuple):
        return list(value.elts)
    return [value]


def _assignment_targets(node: ast.stmt) -> list[ast.expr]:
    if isinstance(node, ast.Assign):
        return list(node.targets)
    if isinstance(node, ast.AnnAssign):
        return [node.target]
    return []


def _module_marker(tree: ast.Module, lines: list[str], imports: dict[str, str]) -> tuple[bool, bool]:
    for node in tree.body:
        targets = _assignment_targets(node)
        if not any(isinstance(target, ast.Name) and target.id == "pytestmark" for target in targets):
            continue
        if any(_is_marker(value, imports) for value in _marker_values(node)):
            return True, _has_reason(lines, node.lineno)
    return False, False


def _decorator_marker(
    decorators: list[ast.expr], lines: list[str], imports: dict[str, str]
) -> tuple[bool, bool]:
    marked = False
    reason = False
    for decorator in decorators:
        if _is_marker(decorator, imports):
            marked = True
            reason = reason or _has_reason(lines, decorator.lineno)
    return marked, reason


def _call_name(node: ast.expr, imports: dict[str, str]) -> str | None:
    if isinstance(node, ast.Name):
        return imports.get(node.id)
    dotted = _dotted(node)
    if dotted is None:
        return None
    root = dotted.partition(".")[0]
    return _resolve(dotted, imports) if root in imports else None


def _is_network_call(name: str) -> bool:
    root, _, rest = name.partition(".")
    if root in _ANY_CALL_ROOTS:
        return bool(rest)
    if root == "socket":
        return rest in _SOCKET_CALLS
    if root == "urllib":
        return rest in _URLLIB_CALLS
    return False


def _argument_names(arguments: ast.arguments) -> set[str]:
    names = {argument.arg for argument in arguments.posonlyargs + arguments.args + arguments.kwonlyargs}
    if arguments.vararg is not None:
        names.add(arguments.vararg.arg)
    if arguments.kwarg is not None:
        names.add(arguments.kwarg.arg)
    return names


def _network_calls(function: TestFunction, imports: dict[str, str]) -> list[tuple[ast.Call, str]]:
    calls = []
    for node in ast.walk(function):
        if isinstance(node, ast.Call):
            name = _call_name(node.func, imports)
            if name is not None and _is_network_call(name):
                calls.append((node, name))
    calls.sort(key=lambda item: (item[0].lineno, item[0].col_offset))
    return calls


def _test_functions(tree: ast.Module) -> list[tuple[TestFunction, list[ast.expr]]]:
    functions: list[tuple[TestFunction, list[ast.expr]]] = []
    for node in tree.body:
        if isinstance(node, ast.FunctionDef | ast.AsyncFunctionDef) and node.name.startswith("test_"):
            functions.append((node, []))
        elif isinstance(node, ast.ClassDef) and node.name.startswith("Test"):
            methods = [
                child
                for child in node.body
                if isinstance(child, ast.FunctionDef | ast.AsyncFunctionDef) and child.name.startswith("test_")
            ]
            functions.extend((method, node.decorator_list) for method in methods)
    return functions


def _is_test_path(relative: Path) -> bool:
    if relative.name == "conftest.py":
        return False
    if any(part in {"test", "tests"} for part in relative.parts[:-1]):
        return True
    if len(relative.parts) != 1:
        return False
    return relative.name.startswith("test_") or relative.name.endswith("_test.py")


def _default_library_path(relative: Path) -> bool:
    return any(
        part in {"Lib", "Lib64"} or _STANDARD_LIBRARY.fullmatch(part) is not None
        for part in relative.parts[:-1]
    )


def _test_files(root: Path) -> list[Path]:
    paths = []
    for path in root.rglob("*.py"):
        relative = path.relative_to(root)
        if any(part.startswith(".") or part in _SKIPPED_DIRECTORIES for part in relative.parts[:-1]):
            continue
        if _default_library_path(relative):
            continue
        if path.is_symlink() or not path.is_file() or not _is_test_path(relative):
            continue
        paths.append(path)
    return sorted(paths)


def _file_findings(root: Path, repository: Repository, path: Path) -> list[Finding]:
    relative = path.relative_to(root).as_posix()
    try:
        source = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as error:
        return [operational(repository, _RULE, relative, f"cannot read test file: {error}")]
    try:
        tree = ast.parse(source, filename=relative)
    except (SyntaxError, ValueError) as error:
        return [operational(repository, _RULE, relative, f"cannot parse test file: {error}")]
    lines = source.splitlines()
    imports = _module_imports(tree)
    module_marked, module_reason = _module_marker(tree, lines, imports)
    findings = []
    for function, class_decorators in _test_functions(tree):
        local_imports = dict(imports)
        _collect_imports(function.body, local_imports)
        for bound in _argument_names(function.args):
            local_imports.pop(bound, None)
        calls = _network_calls(function, local_imports)
        if not calls:
            continue
        marked, reason = _decorator_marker(function.decorator_list, lines, imports)
        class_marked, class_reason = _decorator_marker(class_decorators, lines, imports)
        marked = marked or class_marked or module_marked
        reason = reason or class_reason or module_reason
        call, name = calls[0]
        if not marked:
            message = f"{function.name} calls {name} without @{_MARKER}"
        elif not reason:
            message = f"{function.name} is marked @{_MARKER} but has no nearby reason comment"
        else:
            continue
        findings.append(
            violation(
                repository,
                _RULE,
                relative,
                message,
                severity="warning",
                line=call.lineno,
                column=call.col_offset + 1,
            )
        )
    return findings


def _check(root: Path, repository: Repository) -> list[Finding]:
    findings = []
    for path in _test_files(root):
        findings.extend(_file_findings(root, repository, path))
    return findings


def python_network_rules() -> tuple[Rule, ...]:
    return (
        Rule(
            _RULE,
            "Require a reasoned @pytest.mark.enable_network on tests that use network APIs",
            TagPredicate(all_of=frozenset({"python"})),
            _check,
            None,
            None,
            (),
        ),
    )
