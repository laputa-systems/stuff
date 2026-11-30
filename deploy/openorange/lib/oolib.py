"""Shared configuration, naming and docker-argument construction for the
OpenOrange host stack. Standard library only (Python >= 3.11 for tomllib).

Everything that must agree between OpenRC units, health checks, backups and
the ingress configuration is derived here from `apps.toml` and
`images.lock.json`; no other file repeats an address, name or image reference.
"""
from __future__ import annotations

import http.client
import ipaddress
import fcntl
import json
import os
import re
import secrets
import subprocess
import tempfile
import tomllib
from contextlib import closing
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
NAME_RE = re.compile(r"^[a-z][a-z0-9-]{1,30}$")
HOST_RE = re.compile(r"^(?=.{1,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,}$")
BUCKET_RE = re.compile(r"^[a-z0-9][a-z0-9.-]{2,62}$")
UID = "10001"  # unprivileged uid:gid inside the ingress and identity containers

ENGINE_PORT = 6420
STORE_PORT = 7070

# Reserved: engine admin namespace seeded by the engine itself.
RESERVED_NAMESPACES = {"default"}

# open-orange 1.0.2 hard-codes its pool names (`primaryRivetPoolName = "default"` for
# the Worker's Durable Objects, `services` for its internal services process);
# it cannot be pointed at another pool. Pools are namespace-scoped, so each
# app's isolation is its namespace, and both pools are created in every one.
ORANGE_POOLS = ("default", "services")
PRIMARY_POOL = "default"
RIVET_PATH = "/rivet"


@dataclass(frozen=True)
class RivetDashboard:
    hostname: str
    ip: str
    port: int
    operators: tuple[str, ...]


class ConfigError(Exception):
    pass


@dataclass(frozen=True)
class AppDeployment:
    image: str
    version: int


def read_app_deployment(path: Path) -> AppDeployment:
    text = path.read_text().strip()
    if not text.startswith("{"):
        if not text or any(c.isspace() for c in text):
            raise ConfigError(f"invalid legacy image reference in {path}")
        return AppDeployment(text, 0)
    try:
        value = json.loads(text)
    except ValueError as error:
        raise ConfigError(f"invalid deployment record in {path}") from error
    if (not isinstance(value, dict) or set(value) != {"schema", "image", "version"}
            or type(value["schema"]) is not int or value["schema"] != 1
            or not isinstance(value["image"], str) or not value["image"]
            or any(c.isspace() for c in value["image"])
            or type(value["version"]) is not int or not 0 <= value["version"] <= 0xffffffff):
        raise ConfigError(f"invalid deployment record in {path}")
    return AppDeployment(value["image"], value["version"])


def _replace_deployment(path: Path, deployment: AppDeployment) -> None:
    fd, temporary = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    try:
        with os.fdopen(fd, "w") as out:
            json.dump({"schema": 1, "image": deployment.image, "version": deployment.version}, out)
            out.write("\n")
            out.flush()
            os.fsync(out.fileno())
        os.replace(temporary, path)
        directory = os.open(path.parent, os.O_RDONLY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def set_app_deployment(path: Path, image: str, *, expected_image: str | None = None) -> AppDeployment:
    if not image or any(c.isspace() for c in image):
        raise ConfigError("image must be a nonempty reference without whitespace")
    with path.with_suffix(".image.lock").open("a") as lockfile:
        fcntl.flock(lockfile, fcntl.LOCK_EX)
        current = read_app_deployment(path) if path.exists() else None
        if expected_image is not None and (current is None or current.image != expected_image):
            raise ConfigError("app image changed concurrently; conditional deployment refused")
        if current and current.image == image and current.version > 0:
            return current
        version = (current.version if current else 0) + 1
        if version > 0xffffffff:
            raise ConfigError("app deployment version exhausted")
        if current:
            previous = path.with_suffix(".image.prev")
            _replace_deployment(previous, current)
        deployment = AppDeployment(image, version)
        _replace_deployment(path, deployment)
        return deployment


def _only(d: dict, allowed: set[str], where: str) -> None:
    extra = set(d) - allowed
    if extra:
        raise ConfigError(f"{where}: unknown keys {sorted(extra)}")


def _req(d: dict, key: str, typ, where: str):
    if key not in d:
        raise ConfigError(f"{where}: missing `{key}`")
    if not isinstance(d[key], typ) or isinstance(d[key], bool) != (typ is bool):
        raise ConfigError(f"{where}.{key}: expected {typ.__name__}")
    return d[key]


@dataclass(frozen=True)
class App:
    name: str
    kind: str  # "orange" | "native"
    display: str
    hostnames: tuple[str, ...]
    enabled: bool = True
    namespace: str = ""
    ip: str = ""
    port: int = 0
    buckets: tuple[str, ...] = ()
    upstream: str = ""
    image: str = ""  # repository name for local builds, e.g. "oo-demo"
    memory: str = "1g"
    cpus: float = 1.0
    vars: dict[str, str] = field(default_factory=dict)
    versioning: bool = False
    worker_s3: bool = False
    internet: bool = False
    health_path: str = "/"
    secrets: tuple[str, ...] = ()  # extra Worker secret names, values in apps/NAME.extra.env
    # Hostnames (a subset of `hostnames`) also served on the loopback public listener, for traffic
    # that arrives through an outbound-only tunnel. Everything else is tailnet-only.
    public_hostnames: tuple[str, ...] = ()
    public_deny_paths: tuple[str, ...] = ("/admin",)  # each entry and `entry/*` answer 404 publicly
    public_methods: tuple[str, ...] = ()

    @property
    def container(self) -> str:
        return f"oo-app-{self.name}"

    @property
    def service(self) -> str:
        return f"oo-app.{self.name}"

    @property
    def s3_user(self) -> str:
        return f"app-{self.name}"

    @property
    def env_key(self) -> str:
        return self.name.upper().replace("-", "_")


@dataclass(frozen=True)
class PlatformBridge:
    source_app: str
    ip: str
    port: int
    sample_ppm: int
    resource_service: str
    openorange_version: str
    rivetkit_version: str
    native_version: str


@dataclass
class Config:
    raw: dict
    stack: dict
    network: dict
    ingress: dict
    store: dict
    apps: dict[str, App] = field(default_factory=dict)
    tunnel: dict = field(default_factory=dict)
    dns: dict = field(default_factory=dict)
    engine: dict = field(default_factory=dict)
    rivet: RivetDashboard | None = None
    platform_bridge: PlatformBridge | None = None

    # --- paths -----------------------------------------------------------
    def p(self, key: str, *parts: str) -> Path:
        return Path(self.stack[key]).joinpath(*parts)

    @property
    def etc(self) -> Path:
        return self.p("etc_dir")

    @property
    def state(self) -> Path:
        return self.p("state_dir")

    @property
    def run(self) -> Path:
        return self.p("run_dir")

    @property
    def logs(self) -> Path:
        return self.p("log_dir")

    def app_env(self, app: App) -> Path:
        return self.etc / "apps" / f"{app.name}.env"

    def app_extra_env(self, app: App) -> Path:
        return self.etc / "apps" / f"{app.name}.extra.env"

    def app_image_file(self, app: App) -> Path:
        return self.etc / "apps" / f"{app.name}.image"

    @property
    def engine_env(self) -> Path:
        return self.etc / "engine.env"

    @property
    def store_env(self) -> Path:
        return self.etc / "store.env"

    @property
    def egress_network(self) -> str:
        return f"{self.network['name']}-egress"

    @property
    def engine_url(self) -> str:
        return f"http://{self.network['engine_ip']}:{ENGINE_PORT}"

    @property
    def store_url(self) -> str:
        return f"http://{self.network['store_ip']}:{STORE_PORT}"

    @property
    def public(self) -> dict:
        """The loopback public listener ({bind, port}) or {} when none is configured."""
        return self.ingress.get("public", {})

    def enabled_apps(self) -> list[App]:
        return [a for a in self.apps.values() if a.enabled]

    def orange_apps(self) -> list[App]:
        return [a for a in self.enabled_apps() if a.kind == "orange"]


def _deep_merge(a: dict, b: dict) -> dict:
    out = dict(a)
    for k, v in b.items():
        out[k] = _deep_merge(out[k], v) if isinstance(v, dict) and isinstance(out.get(k), dict) else v
    return out


def load(path: str | os.PathLike | None = None, overlay: str | os.PathLike | None = None) -> Config:
    path = Path(path or os.environ.get("OO_APPS") or ROOT / "apps.toml")
    raw = tomllib.loads(path.read_text())
    overlay = overlay or os.environ.get("OO_OVERLAY")
    if overlay is None:
        # A host-local overlay (rehearsal) lives next to the secrets.
        cand = Path(raw.get("stack", {}).get("etc_dir", "/etc/openorange")) / "overlay.toml"
        overlay = cand if cand.exists() else None
    if overlay:
        raw = _deep_merge(raw, tomllib.loads(Path(overlay).read_text()))
    return validate(raw)


def validate(raw: dict) -> Config:
    _only(raw, {"schema", "stack", "network", "ingress", "store", "engine", "apps", "tunnel", "dns", "rivet", "platform_bridge"}, "apps.toml")
    if raw.get("schema") != 1:
        raise ConfigError("schema must be 1")
    stack, net, ing, store = (raw.get(k, {}) for k in ("stack", "network", "ingress", "store"))
    _only(stack, {"code_dir", "state_dir", "etc_dir", "log_dir", "run_dir"}, "stack")
    for k in ("code_dir", "state_dir", "etc_dir", "log_dir", "run_dir"):
        v = _req(stack, k, str, "stack")
        if not v.startswith("/"):
            raise ConfigError(f"stack.{k} must be absolute")
    _only(net, {"name", "bridge", "subnet", "internal", "store_ip", "engine_ip"}, "network")
    _req(net, "name", str, "network"), _req(net, "bridge", str, "network")
    if len(net["bridge"]) > 15:
        raise ConfigError("network.bridge longer than 15 characters")
    subnet = ipaddress.ip_network(_req(net, "subnet", str, "network"))
    _req(net, "internal", bool, "network")
    for k in ("store_ip", "engine_ip"):
        if ipaddress.ip_address(_req(net, k, str, "network")) not in subnet:
            raise ConfigError(f"network.{k} not inside subnet")
    _only(ing, {"bind", "tls", "dns_env_file", "public"}, "ingress")
    ipaddress.ip_address(_req(ing, "bind", str, "ingress"))
    if ing.get("bind") in ("0.0.0.0", "::", ""):
        raise ConfigError("ingress.bind must be a specific tailnet address, never a wildcard")
    if _req(ing, "tls", str, "ingress") not in ("internal", "acme"):
        raise ConfigError("ingress.tls must be 'internal' or 'acme'")
    _req(ing, "dns_env_file", str, "ingress")
    pub = ing.get("public", {})
    _only(pub, {"bind", "port"}, "ingress.public")
    if pub:
        pbind = ipaddress.ip_address(_req(pub, "bind", str, "ingress.public"))
        if not pbind.is_loopback:
            raise ConfigError("ingress.public.bind must be a loopback address: the public listener is reached only by the local tunnel")
        if not 1024 <= _req(pub, "port", int, "ingress.public") <= 65535:
            raise ConfigError("ingress.public.port must be 1024-65535")
    _only(store, {"region"}, "store")
    _req(store, "region", str, "store")

    engine = raw.get("engine", {})
    if not isinstance(engine, dict):
        raise ConfigError("engine must be a table")
    _only(engine, {"cpus", "memory"}, "engine")
    if "cpus" in engine:
        cpus = engine["cpus"]
        if isinstance(cpus, bool) or not isinstance(cpus, (int, float)) or not cpus > 0:
            raise ConfigError("engine.cpus must be a positive number")
    if "memory" in engine:
        memory = engine["memory"]
        size = re.fullmatch(r"([0-9]+(?:\.[0-9]+)?)([bkmgBKMG]?)", memory) if isinstance(memory, str) else None
        if size is None or float(size[1]) <= 0:
            raise ConfigError("engine.memory must be a positive Docker size such as 3g")

    tunnel = raw.get("tunnel", {})
    _only(tunnel, {"enabled", "id", "metrics_port"}, "tunnel")
    if tunnel:
        _req(tunnel, "enabled", bool, "tunnel")
        if not re.fullmatch(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", _req(tunnel, "id", str, "tunnel")):
            raise ConfigError("tunnel.id must be a UUID")
        port = _req(tunnel, "metrics_port", int, "tunnel")
        if not 1024 <= port <= 65535 or port == pub.get("port"):
            raise ConfigError("tunnel.metrics_port must be 1024-65535 and distinct from the public listener")
        if tunnel["enabled"] and not pub:
            raise ConfigError("tunnel needs the loopback public listener")

    apps: dict[str, App] = {}
    used_ips = {net["store_ip"], net["engine_ip"]}
    used_ns: set[str] = set(RESERVED_NAMESPACES)
    used_hosts: dict[str, str] = {}
    used_buckets: set[str] = set()
    common = {"kind", "display", "hostnames", "enabled", "health_path", "public_hostnames", "public_deny_paths", "public_methods"}
    orange_keys = common | {"namespace", "ip", "port", "buckets", "image", "memory", "cpus", "secrets", "internet", "vars", "worker_s3", "versioning"}
    native_keys = common | {"upstream"}
    for name, a in raw.get("apps", {}).items():
        where = f"apps.{name}"
        if not NAME_RE.match(name):
            raise ConfigError(f"{where}: invalid app name")
        kind = _req(a, "kind", str, where)
        if kind not in ("orange", "native"):
            raise ConfigError(f"{where}.kind must be 'orange' or 'native'")
        _only(a, orange_keys if kind == "orange" else native_keys, where)
        hosts = tuple(_req(a, "hostnames", list, where))
        if not hosts:
            raise ConfigError(f"{where}.hostnames is empty")
        enabled = a.get("enabled", True)
        for h in hosts:
            if not isinstance(h, str) or not HOST_RE.match(h):
                raise ConfigError(f"{where}: invalid hostname {h!r}")
            if enabled:
                if h in used_hosts:
                    raise ConfigError(f"{where}: hostname {h} already used by {used_hosts[h]}")
                used_hosts[h] = name
        pubs = tuple(a.get("public_hostnames", []))
        if pubs and not pub:
            raise ConfigError(f"{where}: public_hostnames needs an [ingress.public] table")
        if not set(pubs) <= set(hosts):
            raise ConfigError(f"{where}: public_hostnames must be a subset of hostnames: {sorted(set(pubs) - set(hosts))}")
        deny = tuple(a.get("public_deny_paths", ["/admin"]))
        if not all(isinstance(p, str) and re.match(r"^/[A-Za-z0-9._~/-]*[A-Za-z0-9._~-]$", p) for p in deny):
            raise ConfigError(f"{where}.public_deny_paths must be absolute path prefixes without a trailing slash")
        methods = a.get("public_methods", [])
        if not isinstance(methods, list) or any(not isinstance(method, str) or method not in {"GET", "HEAD", "OPTIONS", "POST", "PUT", "PATCH", "DELETE"} for method in methods) or len(methods) != len(set(methods)):
            raise ConfigError(f"{where}.public_methods must list distinct HTTP methods")
        if methods and not pubs:
            raise ConfigError(f"{where}.public_methods requires public_hostnames")
        kw = dict(name=name, kind=kind, display=a.get("display", name), hostnames=hosts, enabled=enabled,
                  health_path=a.get("health_path", "/"), public_hostnames=pubs, public_deny_paths=deny, public_methods=tuple(methods))
        if kind == "orange":
            ns = _req(a, "namespace", str, where)
            ip = _req(a, "ip", str, where)
            port = _req(a, "port", int, where)
            if not NAME_RE.match(ns):
                raise ConfigError(f"{where}: invalid namespace name")
            if ipaddress.ip_address(ip) not in subnet:
                raise ConfigError(f"{where}.ip outside {subnet}")
            if not 1 <= port <= 65535:
                raise ConfigError(f"{where}.port out of range")
            buckets = tuple(a.get("buckets", []))
            for b in buckets:
                if not isinstance(b, str) or not BUCKET_RE.match(b):
                    raise ConfigError(f"{where}: invalid bucket {b!r}")
            if enabled:
                for what, val, used in (("namespace", ns, used_ns), ("ip", ip, used_ips)):
                    if val in used:
                        raise ConfigError(f"{where}: {what} {val} already used")
                    used.add(val)
                dup = set(buckets) & used_buckets
                if dup:
                    raise ConfigError(f"{where}: buckets {sorted(dup)} already belong to another app")
                used_buckets |= set(buckets)
            versioning = a.get("versioning", False)
            if type(versioning) is not bool:
                raise ConfigError(f"{where}.versioning must be boolean")
            worker_s3 = a.get("worker_s3", False)
            if type(worker_s3) is not bool:
                raise ConfigError(f"{where}.worker_s3 must be boolean")
            internet = a.get("internet", False)
            if type(internet) is not bool:
                raise ConfigError(f"{where}.internet must be boolean")
            variables = a.get("vars", {})
            if not isinstance(variables, dict) or not all(isinstance(k, str) and isinstance(v, str) and "\n" not in v and "\r" not in v for k, v in variables.items()):
                raise ConfigError(f"{where}.vars must map names to single-line strings")
            secrets_ = tuple(a.get("secrets", []))
            if set(variables) & set(secrets_):
                raise ConfigError(f"{where}: vars and secrets overlap")
            for sname in (*secrets_, *variables):
                if not isinstance(sname, str) or not re.match(r"^[A-Z][A-Z0-9_]{1,63}$", sname) or sname == "GATEWAY_SECRET" or sname.startswith(("RIVET", "ORANGE_", "OO_", "S3_")):
                    raise ConfigError(f"{where}: invalid secret name {sname!r}")
            kw.update(versioning=versioning, worker_s3=worker_s3, vars=dict(variables), internet=internet, secrets=secrets_, namespace=ns, ip=ip, port=port, buckets=buckets, image=a.get("image", ""),
                      memory=a.get("memory", "1g"), cpus=float(a.get("cpus", 1.0)))
        else:
            up = _req(a, "upstream", str, where)
            host, _, port = up.rpartition(":")
            ipaddress.ip_address(host)
            if not port.isdigit():
                raise ConfigError(f"{where}.upstream must be IP:PORT")
            kw.update(upstream=up)
        apps[name] = App(**kw)
    dns = raw.get("dns", {})
    _only(dns, {"enabled"}, "dns")
    if "enabled" in dns and type(dns["enabled"]) is not bool:
        raise ConfigError("dns.enabled must be boolean")
    if dns.get("enabled") and not any(app.public_hostnames for app in apps.values()):
        raise ConfigError("split DNS requires declared public hostnames")
    rivet = None
    dashboard = raw.get("rivet", {})
    if not isinstance(dashboard, dict):
        raise ConfigError("rivet must be a table")
    _only(dashboard, {"enabled", "hostname", "ip", "port", "operators"}, "rivet")
    if dashboard and _req(dashboard, "enabled", bool, "rivet"):
        hostname = _req(dashboard, "hostname", str, "rivet")
        ip = _req(dashboard, "ip", str, "rivet")
        port = _req(dashboard, "port", int, "rivet")
        operators = _req(dashboard, "operators", list, "rivet")
        if hostname not in used_hosts or any(hostname in app.public_hostnames for app in apps.values()):
            raise ConfigError("rivet.hostname must be an existing private application hostname")
        try:
            address = ipaddress.ip_address(ip)
        except ValueError as error:
            raise ConfigError("rivet.ip must be a private bridge address") from error
        if address not in subnet or ip in used_ips or address in (subnet.network_address, subnet.broadcast_address):
            raise ConfigError("rivet.ip must be an unused private bridge address")
        if not 1024 <= port <= 65535:
            raise ConfigError("rivet.port must be 1024-65535")
        if not 1 <= len(operators) <= 32 or any(not isinstance(identity, str) or not re.fullmatch(r"user:[A-Za-z0-9@._+%-]+", identity) for identity in operators):
            raise ConfigError("rivet.operators must explicitly list user identities")
        if len(set(operators)) != len(operators):
            raise ConfigError("rivet.operators must be distinct")
        rivet = RivetDashboard(hostname, ip, port, tuple(operators))
    bridge = raw.get("platform_bridge", {})
    if not isinstance(bridge, dict):
        raise ConfigError("platform_bridge must be a table")
    _only(bridge, {"enabled", "source_app", "ip", "port", "sample_ppm", "resource_service", "openorange_version", "rivetkit_version", "native_version"}, "platform_bridge")
    platform = None
    if bridge and _req(bridge, "enabled", bool, "platform_bridge"):
        enabled = True
        source = _req(bridge, "source_app", str, "platform_bridge")
        ip = _req(bridge, "ip", str, "platform_bridge")
        port = _req(bridge, "port", int, "platform_bridge")
        sample = _req(bridge, "sample_ppm", int, "platform_bridge")
        service = _req(bridge, "resource_service", str, "platform_bridge")
        orange = _req(bridge, "openorange_version", str, "platform_bridge")
        kit = _req(bridge, "rivetkit_version", str, "platform_bridge")
        native = _req(bridge, "native_version", str, "platform_bridge")
        if source != "stats" or source not in apps or apps[source].kind != "orange" or not apps[source].enabled:
            raise ConfigError("platform_bridge source must be enabled Stats")
        try:
            address = ipaddress.ip_address(ip)
        except ValueError as error:
            raise ConfigError("platform_bridge.ip invalid") from error
        if address not in subnet or ip in used_ips or (rivet is not None and ip == rivet.ip) or address in (subnet.network_address, subnet.broadcast_address) or not net["internal"]:
            raise ConfigError("platform_bridge requires an unused internal bridge address")
        if not 1024 <= port <= 65535 or not 1 <= sample <= 1000000:
            raise ConfigError("platform_bridge port or sample out of range")
        if not all(re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}", x) for x in (service, orange, kit, native)):
            raise ConfigError("invalid platform_bridge resource or version")
        if enabled:
            platform = PlatformBridge(source, ip, port, sample, service, orange, kit, native)
    return Config(raw, stack, net, ing, store, apps, tunnel, dns, engine, rivet, platform)


def dns_routes(cfg: Config) -> dict[str, list[str]]:
    hosts = sorted({host for app in cfg.enabled_apps() for host in app.public_hostnames})
    if not cfg.dns.get("enabled") or not hosts:
        raise ConfigError("split DNS is disabled")
    return {host: [cfg.ingress["bind"]] for host in hosts}


def dns_config(cfg: Config) -> str:
    hosts = sorted(dns_routes(cfg))
    pattern = "(?i)^(" + "|".join(host.replace(".", "[.]") for host in hosts) + ")[.]$"
    return "\n".join([
        " ".join(hosts) + " {", f"    bind {cfg.ingress['bind']}",
        "    template IN A {", f"        match {pattern}",
        '        answer "{{ .Name }} 60 IN A ' + cfg.ingress["bind"] + '"',
        "        fallthrough", "    }",
        "    template IN AAAA {", f"        match {pattern}",
        "        rcode NOERROR", "        fallthrough", "    }",
        "    forward . 1.1.1.1 1.0.0.1 {", "        max_concurrent 64", "    }",
        "    cache 60", "    errors", "}", "",
    ])


def tunnel_config(cfg: Config) -> dict:
    if not cfg.tunnel.get("enabled") or not cfg.public:
        raise ConfigError("public tunnel is disabled")
    service = f"http://{cfg.public['bind']}:{cfg.public['port']}"
    rules = [{"hostname": host, "service": service}
             for app in cfg.enabled_apps() for host in app.public_hostnames]
    return {"config": {"ingress": [*rules, {"service": "http_status:404"}]}}


# --- images ------------------------------------------------------------------
def lock() -> dict:
    return json.loads((ROOT.parent / "images.lock.json").read_text())


def image_ref(key: str) -> str:
    img = lock()["images"][key]
    return f"{img['repository']}@{img['index_digest']}"


ENGINE_IMAGE_FILE = "engine.image"


def engine_image(cfg: "Config") -> str:
    """The Engine image the live unit runs: a locally built image ID selected with `oo set-engine-image`, or the upstream pin."""
    selected = cfg.etc / ENGINE_IMAGE_FILE
    if not selected.exists():
        return image_ref("engine")
    image = selected.read_text().strip()
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", image):
        raise ConfigError(f"{selected} must hold one sha256 image ID")
    return image


def local_tag(key: str) -> str:
    return lock()["local_builds"][key]["tag"]


# --- env files ---------------------------------------------------------------
def read_env(path: Path) -> dict[str, str]:
    out: dict[str, str] = {}
    if not path.exists():
        return out
    for line in path.read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            k, v = line.split("=", 1)
            out[k] = v
    return out


def write_env(path: Path, items: dict[str, str], header: str = "") -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    body = (f"# {header}\n" if header else "") + "".join(f"{k}={v}\n" for k, v in items.items())
    tmp = path.with_name(path.name + ".tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(body)
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)


def token(nbytes: int = 32) -> str:
    return secrets.token_hex(nbytes)


def app_readiness(cfg: Config, app: App, route: RecoveryRoute | None = None) -> tuple[int, str]:
    """Readiness of the local app, or of the off-host writer that a recovery route sends it to."""
    writer = route is not None and route.writer
    env = read_env(cfg.etc / "apps" / f"{app.name}.recovery.env" if writer else cfg.app_env(app))
    if writer:
        host, _, port_text = route.upstream.rpartition(":")
        port = int(port_text)
    else:
        host, port = app.ip, app.port
    headers = {"Host": app.hostnames[0], "X-OO-Ingress": "tailnet",
               "Stats-Tailnet-Identity": "user:readiness@openorange.invalid"}
    if env.get("GATEWAY_SECRET"):
        headers["Stats-Gateway-Secret"] = env["GATEWAY_SECRET"]
    with closing(http.client.HTTPConnection(host, port, timeout=4)) as conn:
        try:
            conn.request("GET", app.health_path, headers=headers)
            response = conn.getresponse()
        except (OSError, http.client.HTTPException):
            return 0, ""
        status = response.status
        if status == 200:
            return status, ""
        try:
            data = response.read(4096)
        except (OSError, http.client.HTTPException):
            return status, ""
    try:
        payload = json.loads(data)
    except ValueError:
        return status, ""
    error = payload.get("error", payload) if isinstance(payload, dict) else None
    if not isinstance(error, dict):
        return status, ""
    code, group = error.get("code"), error.get("group")
    if not isinstance(code, str) or not re.fullmatch(r"[a-z][a-z0-9_.-]{0,79}", code):
        return status, ""
    if isinstance(group, str) and re.fullmatch(r"[a-z][a-z0-9_-]{0,39}", group) and "." not in code:
        code = f"{group}.{code}"
    return status, code


# --- docker run arguments ------------------------------------------------------
COMMON = ["run", "--rm", "--log-driver", "none", "--security-opt", "no-new-privileges", "--cap-drop", "ALL"]


def _net(cfg: Config, ip: str) -> list[str]:
    return ["--network", cfg.network["name"], "--ip", ip]


def engine_args(cfg: Config, name: str, ip: str, env_file: Path, config_file: Path, log_dir: Path, objects_dir: Path,
                detach: bool = False, *, image: str | None = None) -> list[str]:
    """`docker run` arguments for one Engine instance. Shared by the live unit and the restore rehearsal."""
    # The Engine takes an ownership lock next to its object tier under /var/lib/rivet, so that
    # directory is a tmpfs with the two data directories bind-mounted into it.
    limits = []
    if cfg.engine.get("cpus") is not None:
        limits += ["--cpus", str(cfg.engine["cpus"])]
    if cfg.engine.get("memory") is not None:
        limits += ["--memory", cfg.engine["memory"]]
    return COMMON + (["-d"] if detach else []) + [
        "--name", name, *_net(cfg, ip), "--read-only", "--stop-timeout", "120",
        "--tmpfs", f"/var/lib/rivet:uid={UID},gid={UID},mode=0700", "--ulimit", "nofile=1048576:1048576",
        *limits, "--user", f"{UID}:{UID}", "--env-file", str(env_file),
        "-v", f"{config_file}:/etc/rivet/config.json:ro",
        "-v", f"{log_dir}:/var/lib/rivet/log", "-v", f"{objects_dir}:/var/lib/rivet/objects",
        "--tmpfs", "/tmp", image or image_ref("engine")]


def store_args(cfg: Config, name: str, ip: str, env_file: Path, *, data_dir: Path, versions_dir: Path,
               iam_dir: Path, admin_dir: Path, detach: bool = False, image: str | None = None) -> list[str]:
    return COMMON + (["-d"] if detach else []) + ["--name", name, *_net(cfg, ip), "--read-only", "--user", f"{UID}:{UID}",
                         "--env-file", str(env_file),
                         "-v", f"{data_dir}:/data", "-v", f"{versions_dir}:/versions",
                         "-v", f"{iam_dir}:/iam", "-v", f"{admin_dir}:/run/adm",
                         "--tmpfs", "/tmp",
                         image or image_ref("store"),
                         "--port", f":{STORE_PORT}", "--admin-port", "/run/adm/admin.sock",
                         "--region", cfg.store["region"], "--iam-dir", "/iam", "--health", "/health",
                         "--quiet", "posix", "--fsync", "--versioning-dir", "/versions", "/data"]


OO_SLICE = "oo.slice"
SLICE_RESERVATION = (("cpu.weight", "10000"), ("memory.min", str(6 << 30)), ("memory.swap.max", "0"))
IO_LATENCY_TARGET_US = 10000


def cgroup_slice(role: str) -> str:
    """Stable cgroup v2 parent for a long-lived container, so host agents can read its counters across recreation.

    The host agent maps `a-b.slice` to `a.slice/a-b.slice`; hyphens inside the role become underscores so one
    role's slice is never nested inside another's (`discover` and `discover-preview`)."""
    return f"/{OO_SLICE}/oo-{role.replace('-', '_')}.slice"


def _whole_disk(path: Path, sys_dev_block: Path) -> str:
    device = os.stat(path).st_dev
    block = (sys_dev_block / f"{os.major(device)}:{os.minor(device)}").resolve()
    if (block / "partition").exists():
        block = block.parent
    return (block / "dev").read_text().strip()


def reserve_slice(state: Path, *, cgroup_root: Path = Path("/sys/fs/cgroup"), sys_dev_block: Path = Path("/sys/dev/block")) -> None:
    """Give every OpenOrange container precedence over other host work for CPU, memory and the state disk.

    Host builds and unrelated containers otherwise starve the Engine until its storage refuses work and its
    worker lease expires. cgroup v2 io.latency takes the whole-disk MAJ:MIN, not the partition."""
    slice_dir = cgroup_root / OO_SLICE
    slice_dir.mkdir(exist_ok=True)
    for name, value in SLICE_RESERVATION:
        (slice_dir / name).write_text(value)
    (slice_dir / "io.latency").write_text(f"{_whole_disk(state, sys_dev_block)} target={IO_LATENCY_TARGET_US}")


def run_args(cfg: Config, service: str, app: str | None = None) -> list[str]:
    args = _run_args(cfg, service, app)
    return [args[0], "--cgroup-parent", cgroup_slice(app if service == "app" and app else service), *args[1:]]


def _run_args(cfg: Config, service: str, app: str | None = None) -> list[str]:
    n = cfg.network
    if service == "dns":
        if not cfg.dns.get("enabled"):
            raise ConfigError("split DNS is disabled")
        return COMMON + ["--name", "oo-dns", "--network", "host", "--read-only", "--stop-timeout", "10",
                         "--user", f"{UID}:{UID}", "--cap-add", "NET_BIND_SERVICE", "--memory", "64m",
                         "--cpus", "0.25", "--pids-limit", "64", "-v", f"{cfg.etc}/dns/Corefile:/Corefile:ro",
                         image_ref("coredns"), "-conf", "/Corefile"]
    if service == "store":
        return store_args(cfg, "oo-store", n["store_ip"], cfg.store_env, data_dir=cfg.state / "store" / "data",
                          versions_dir=cfg.state / "store" / "versions", iam_dir=cfg.state / "store" / "iam", admin_dir=cfg.run / "store-admin")
    if service == "engine":
        return engine_args(cfg, "oo-engine", n["engine_ip"], cfg.engine_env, cfg.etc / "engine" / "config.json",
                           cfg.state / "engine" / "log", cfg.state / "engine" / "objects", image=engine_image(cfg))
    if service == "tunnel":
        if not cfg.tunnel.get("enabled"):
            raise ConfigError("tunnel is disabled")
        return COMMON + ["--name", "oo-tunnel", "--network", "host", "--read-only", "--user", f"{UID}:{UID}",
                         "--env-file", str(cfg.etc / "tunnel.env"), "--memory", "128m", "--cpus", "0.5", "--pids-limit", "64",
                         "--tmpfs", "/tmp", image_ref("cloudflared"), "tunnel", "--no-autoupdate", "--metrics",
                         f"127.0.0.1:{cfg.tunnel['metrics_port']}", "run"]
    if service == "identity":
        return COMMON + ["--name", "oo-identity", "--network", "none", "--read-only", "--user", f"{UID}:{UID}",
                         "-v", "/var/run/tailscale:/var/run/tailscale:ro",
                         "-v", f"{cfg.run}/identity:/run/identity",
                         "--memory", "64m", "--pids-limit", "32", local_tag("identity")]
    if service == "platform":
        bridge = cfg.platform_bridge
        if bridge is None:
            raise ConfigError("platform bridge is disabled")
        image_file = cfg.etc / "platform.image"
        if not image_file.is_file():
            raise ConfigError("platform bridge image missing")
        image = image_file.read_text().strip()
        if not re.fullmatch(r"sha256:[0-9a-f]{64}", image):
            raise ConfigError("platform bridge requires a pinned image ID")
        return COMMON + ["--name", "oo-platform", *_net(cfg, bridge.ip), "--read-only", "--user", f"{UID}:{UID}",
                         "--env-file", str(cfg.etc / "platform.env"), "--env", f"PLATFORM_BRIDGE_RELEASE=platform-{image[7:19]}",
                         "--memory", "128m", "--cpus", "0.5", "--pids-limit", "64", "--stop-timeout", "15",
                         "-v", f"{cfg.etc}/platform/policy.json:/run/secrets/platform-policy.json:ro", image]
    if service == "rivet":
        if cfg.rivet is None:
            raise ConfigError("Rivet dashboard is disabled")
        image = (cfg.etc / "rivet.image").read_text().strip()
        if not re.fullmatch(r"sha256:[0-9a-f]{64}", image):
            raise ConfigError("Rivet dashboard requires a pinned image ID")
        return COMMON + ["--name", "oo-rivet", *_net(cfg, cfg.rivet.ip), "--read-only", "--user", f"{UID}:{UID}",
                         "--env", f"PORT={cfg.rivet.port}",
                         "--memory", "128m", "--cpus", "0.5", "--pids-limit", "64", "--stop-timeout", "15",
                         "-v", f"{cfg.etc}/rivet/config.json:/run/secrets/rivet-explorer.json:ro", image]
    if service == "ingress":
        args = COMMON + ["--cap-add", "NET_BIND_SERVICE", "--name", "oo-ingress", "--network", "host",
                         "--read-only", "--user", f"{UID}:{UID}", "--stop-timeout", "30",
                         "--env-file", str(cfg.etc / "ingress.env"),
                         "-v", f"{cfg.etc}/ingress/Caddyfile:/etc/caddy/Caddyfile:ro",
                         "-v", f"{cfg.state}/caddy/data:/data", "-v", f"{cfg.state}/caddy/config:/config",
                         "-v", f"{cfg.run}/identity:/run/identity", "-v", f"{cfg.run}/caddy:/run/caddy",
                         "--tmpfs", "/tmp"]
        if cfg.ingress["tls"] == "acme":
            dns = Path(cfg.ingress["dns_env_file"])
            if not dns.exists():
                raise ConfigError(f"ingress.tls = acme but {dns} does not exist (CF_API_TOKEN pending)")
            args += ["--env-file", str(dns)]
        return args + [local_tag("caddy"), "caddy", "run", "--config", "/etc/caddy/Caddyfile", "--adapter", "caddyfile"]
    if service == "app":
        a = cfg.apps[app] if app else None
        if a is None or a.kind != "orange":
            raise ConfigError(f"unknown orange app {app!r}")
        img_file = cfg.app_image_file(a)
        if not img_file.exists():
            raise ConfigError(f"no image deployed for {a.name}: run `oo set-image {a.name} IMAGE`")
        deployment = read_app_deployment(img_file)
        network = (["--network", f"name={n['name']},ip={a.ip}", "--network", cfg.egress_network]
                   if a.internet else _net(cfg, a.ip))
        attributes = []
        if cfg.platform_bridge is not None and a.name == cfg.platform_bridge.source_app:
            reference = deployment.image.rsplit("/", 1)[-1]
            tag = reference.replace(":", "-")
            attributes = ["--env", f"OTEL_RESOURCE_ATTRIBUTES=service.version={tag},openorange.version={cfg.platform_bridge.openorange_version}"]
        return COMMON + ["--name", a.container, *network, "--read-only", "--stop-timeout", "30",
                         "--user", "1000:1000", "--memory", a.memory, "--cpus", str(a.cpus), "--pids-limit", "512",
                         "--env-file", str(cfg.app_env(a)), *(["--env-file", str(cfg.app_extra_env(a))] if cfg.app_extra_env(a).exists() else []), "--tmpfs", "/tmp", "--tmpfs", "/app/.open-orange", "--tmpfs", "/home/node:uid=1000,gid=1000",
                         "--env", f"PORT={a.port}", "--env", f"RIVET_NODE_VERSION={deployment.version}", *attributes, deployment.image]
    raise ConfigError(f"unknown service {service!r}")


def docker(*args: str, check: bool = True, capture: bool = True, input: str | None = None, timeout: float | None = None) -> subprocess.CompletedProcess:
    return subprocess.run(["docker", *args], check=check, capture_output=capture, text=True, input=input, timeout=timeout)


# ------------------------------------------------------------------ recovery routes
@dataclass(frozen=True)
class RecoveryRoute:
    upstream: str
    read_hosts: tuple[str, ...]
    deny_paths: tuple[str, ...]
    snapshot_at: str | None
    mode: str = "reader"
    standby: tuple[str, ...] = ()
    health_uri: str | None = None

    @property
    def writer(self) -> bool:
        return not self.read_hosts

    @property
    def primary(self) -> bool:
        return self.mode == "primary"


def private_address(address) -> bool:
    match = re.fullmatch(r"([0-9.]+):([1-9][0-9]{0,4})", address) if isinstance(address, str) else None
    try:
        return bool(match) and ipaddress.IPv4Address(match[1]).is_private and int(match[2]) <= 65535
    except ValueError:
        return False


def load_recovery_routes(cfg) -> dict[str, RecoveryRoute]:
    path = cfg.etc / "recovery-routes.json"
    try:
        raw = json.loads(path.read_text())
    except FileNotFoundError:
        return {}
    except (ValueError, OSError) as error:
        raise ConfigError(f"{path}: cannot read recovery routes") from error
    if not isinstance(raw, dict):
        raise ConfigError(f"{path}: expected routes keyed by application")
    routes = {}
    for name, spec in raw.items():
        app = cfg.apps.get(name)
        where = f"{path}: {name}"
        if app is None or not app.enabled or app.kind != "orange" or not isinstance(spec, dict):
            raise ConfigError(f"{where}: expected an enabled Orange app and a route object")
        if set(spec) - {"mode", "upstream", "hosts", "deny_paths", "snapshot_at", "standby", "health_uri"}:
            raise ConfigError(f"{where}: unknown route field")
        address = spec.get("upstream")
        if not private_address(address):
            raise ConfigError(f"{where}: upstream must be a private IPv4 address and port")
        if spec.get("mode") == "writer":
            if app.public_hostnames or set(spec) != {"mode", "upstream"}:
                raise ConfigError(f"{where}: writer recovery requires a tailnet-only app and no read options")
            routes[name] = RecoveryRoute(address, (), (), None, "writer")
            continue
        if spec.get("mode") == "primary":
            if set(spec) - {"mode", "upstream", "standby", "health_uri"}:
                raise ConfigError(f"{where}: primary recovery requires no read options")
            standby, health_uri = spec.get("standby", []), spec.get("health_uri")
            if not isinstance(standby, list) or len(standby) > 3 or not all(private_address(item) for item in standby) or len({address, *standby}) != len(standby) + 1:
                raise ConfigError(f"{where}: standby must list up to three other private IPv4 addresses and ports")
            if (health_uri is None) != (not standby) or (health_uri is not None and not (isinstance(health_uri, str) and re.fullmatch(r"/[A-Za-z0-9._~/-]{1,128}", health_uri))):
                raise ConfigError(f"{where}: standby upstreams require a health_uri path, and a health_uri requires standby upstreams")
            routes[name] = RecoveryRoute(address, (), (), None, "primary", tuple(standby), health_uri)
            continue
        if "standby" in spec or "health_uri" in spec:
            raise ConfigError(f"{where}: standby and health_uri apply only to primary routes")
        hosts, paths, snapshot = spec.get("hosts"), spec.get("deny_paths"), spec.get("snapshot_at")
        if spec.get("mode") != "reader" or not isinstance(hosts, list) or not hosts or any(
            host not in app.public_hostnames for host in hosts
        ):
            raise ConfigError(f"{where}: reader requires a list of configured public hostnames")
        if not isinstance(paths, list) or any(
            not isinstance(value, str) or not re.fullmatch(r"(?:/[A-Za-z0-9_-]+)+", value) for value in paths
        ):
            raise ConfigError(f"{where}: reader requires a list of excluded path prefixes")
        if snapshot is not None and (
            not isinstance(snapshot, str) or not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z", snapshot)
        ):
            raise ConfigError(f"{where}: snapshot_at must be a UTC timestamp")
        routes[name] = RecoveryRoute(address, tuple(dict.fromkeys(hosts)), tuple(dict.fromkeys(paths)), snapshot)
    return routes
