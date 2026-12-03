import argparse
import functools
import hashlib
import http.server
import io
import json
import os
from pathlib import Path
import pwd
import shlex
import shutil
import signal
import socket
import ssl
import subprocess
import sys
import tarfile
import tempfile
import threading
import urllib.parse
from typing import override



def main():
    parser = argparse.ArgumentParser(description="Exercise an exported Cargo binary against isolated HTTPS and SSH peers")
    parser.add_argument("cargo", type=Path, help="exact exported release Cargo binary")
    parser.add_argument("fixtures", type=Path, help="directory containing server-chain.pem and private-root.pem")
    parser.add_argument("--untrusted-ca", type=Path, default=Path("/etc/ssl/cert.pem" if sys.platform == "darwin" else "/etc/ssl/certs/ca-certificates.crt"), help="valid CA bundle unrelated to the test server")
    parser.add_argument("--git-backend", choices=("default", "libgit2", "cli"), default="default")
    parser.add_argument("--transport", choices=("all", "sparse", "git-https", "git-ssh"), default="all")
    args = parser.parse_args()
    if sys.platform not in ("darwin", "linux"):
        parser.error("supported platforms are Linux and macOS")
    cargo = str(args.cargo.resolve())
    fixtures = args.fixtures.resolve()
    untrusted_ca = args.untrusted_ca.resolve(strict=True)
    untrusted_context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    untrusted_context.load_verify_locations(cafile=str(untrusted_ca))
    if not untrusted_context.get_ca_certs():
        raise ValueError(f"untrusted CA bundle has no CA certificates: {untrusted_ca}")
    base = Path(tempfile.mkdtemp(prefix="cargo-trust-"))
    env = {k: v for k, v in os.environ.items() if not (k.lower() in {"http_proxy", "https_proxy", "all_proxy", "ssh_auth_sock", "ssh_agent_pid"} or k.startswith(("CARGO_", "GIT_", "SSH_")) or k in {"SSL_CERT_FILE", "SSL_CERT_DIR", "XDG_CONFIG_HOME"})}
    env.update(HOME=str(base), GIT_CONFIG_NOSYSTEM="1", CARGO_NET_RETRY="0", CARGO_HTTP_TIMEOUT="8", NO_PROXY="*", no_proxy="*")
    git = shutil.which("git", path=env.get("PATH"))
    if git is None:
        raise RuntimeError("git is required for the fixture")
    wrapper_dir = base / "bin"
    wrapper_dir.mkdir()
    git_fetch = base / "git-fetch-invoked"
    wrapper = wrapper_dir / "git"
    wrapper.write_text(
        "#!/bin/sh\n"
        f"for arg do if [ \"$arg\" = fetch ]; then : > {shlex.quote(str(git_fetch))}; fi; done\n"
        f"exec {shlex.quote(git)} \"$@\"\n"
    )
    wrapper.chmod(0o755)
    env["PATH"] = str(wrapper_dir) + os.pathsep + env.get("PATH", os.defpath)
    if args.git_backend == "libgit2":
        env["CARGO_NET_GIT_FETCH_WITH_CLI"] = "false"
    elif args.git_backend == "cli":
        env["CARGO_NET_GIT_FETCH_WITH_CLI"] = "true"


    def run(args, *, cwd=base, extra=None, check=True):
        process = subprocess.Popen(args, cwd=cwd, env={**env, **(extra or {})}, stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, text=True, start_new_session=True)
        try:
            output, _ = process.communicate(timeout=120)
        except BaseException:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            process.communicate()
            raise
        result = subprocess.CompletedProcess(args, process.returncode, output)
        if check and result.returncode:
            raise RuntimeError(f"{args}: exit {result.returncode}\n{result.stdout}")
        return result


    def project(path, name, deps=""):
        (path / "src").mkdir(parents=True)
        (path / "Cargo.toml").write_text(f'[package]\nname="{name}"\nversion="0.1.0"\nedition="2021"\n{deps}')
        (path / "src/lib.rs").write_text("pub const ANSWER: u8 = 42;\n")


    def fetch(path, extra, trusted, network_observer=None, stop_peer=None):
        case_env = {"CARGO_HOME": str(path / "cargo-home"), **extra}
        before = len(network_observer) if network_observer is not None else None
        git_fetch.unlink(missing_ok=True)
        result = run([cargo, "fetch"], cwd=path, extra=case_env, check=False)
        if path.name.startswith("git-"):
            expected_cli = args.git_backend == "cli"
            if git_fetch.exists() != expected_cli:
                raise RuntimeError(f"{path.name}: unexpected Git CLI selection; output: {result.stdout}")
        if trusted:
            if result.returncode:
                raise RuntimeError(result.stdout)
            if network_observer is not None and len(network_observer) == before:
                raise RuntimeError("trusted fetch did not reach the peer")
            after = len(network_observer) if network_observer is not None else None
            if stop_peer is not None:
                stop_peer()
            run([cargo, "fetch", "--locked", "--offline"], cwd=path, extra=case_env)
            if network_observer is not None and len(network_observer) != after:
                raise RuntimeError("offline fetch reached the peer")
            print(f"{path.name}: trusted and offline passed", flush=True)
        else:
            if not result.returncode:
                raise RuntimeError(f"{path.name}: untrusted peer accepted")
            if network_observer is not None and len(network_observer) != before:
                raise RuntimeError(f"{path.name}: untrusted request reached HTTP handler")
            if not any(term in result.stdout.lower() for term in ("certificate", "issuer", "host key", "known_hosts", "known hosts", "ssh host")):
                raise RuntimeError(f"{path.name}: rejection did not identify a trust failure: {result.stdout}")
            if path.name.endswith("unknown-ca") and not any(
                term in result.stdout.lower()
                for term in ("unknownissuer", "unknown issuer", "unable to get local issuer", "unable to verify the first certificate")
            ):
                raise RuntimeError(f"{path.name}: rejection was not an unknown issuer: {result.stdout}")
            print(f"{path.name}: untrusted rejected: {result.stdout.strip()}", flush=True)


    print(f"git backend: {args.git_backend}; transport: {args.transport}", flush=True)
    print(f"binary sha256: {hashlib.sha256(Path(cargo).read_bytes()).hexdigest()}", flush=True)
    print(run([cargo, "-Vv"]).stdout, flush=True)
    www = base / "www"
    www.mkdir()
    git_project = www / "git-crate"
    project(git_project, "git-crate")
    for git_args in (("init", "-q"), ("add", "."), ("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "fixture")):
        run(["git", *git_args], cwd=git_project)
    requests = []


    class Handler(http.server.SimpleHTTPRequestHandler):
        @override
        def do_GET(self):
            requests.append(self.path)
            if self.path.startswith("/git-crate/"):
                self.smart()
            else:
                super().do_GET()

        def do_POST(self):
            requests.append(self.path)
            self.smart()

        def smart(self):
            uri = urllib.parse.urlsplit(self.path)
            body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
            advertise = self.command == "GET"
            if not ((advertise and uri.query == "service=git-upload-pack") or (not advertise and uri.path.endswith("/git-upload-pack"))):
                raise RuntimeError(self.path)
            args = ["git", "upload-pack", "--stateless-rpc"]
            if advertise:
                args.append("--advertise-refs")
            result = subprocess.run([*args, str(git_project)], input=body, capture_output=True, check=True, timeout=10, env=env)
            payload = (b"001e# service=git-upload-pack\n0000" if advertise else b"") + result.stdout
            self.send_response(200)
            self.send_header("Content-Type", "application/x-git-upload-pack-" + ("advertisement" if advertise else "result"))
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

        @override
        def log_message(self, format, *_args):
            pass


    peer = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Handler, directory=str(www)))
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(fixtures / "server-chain.pem")
    peer.socket = tls.wrap_socket(peer.socket, server_side=True)
    thread = threading.Thread(target=peer.serve_forever)
    thread.start()
    try:
        name = "pin-probe"
        crate = base / name
        project(crate, name)
        archive = io.BytesIO()
        with tarfile.open(fileobj=archive, mode="w:gz") as output:
            output.add(crate, arcname=f"{name}-0.1.0")
        blob = archive.getvalue()
        (www / "download").mkdir()
        (www / "download" / f"{name}.crate").write_bytes(blob)
        index = www / "index" / "pi" / "n-"
        index.mkdir(parents=True)
        (index / name).write_text(json.dumps(dict(name=name, vers="0.1.0", deps=[], cksum=hashlib.sha256(blob).hexdigest(), features={}, yanked=False)) + "\n")
        (www / "index/config.json").write_text(json.dumps({"dl": f"https://localhost:{peer.server_port}/download/{{crate}}.crate"}))
        for kind in ("sparse", "git-https"):
            if args.transport not in ("all", kind):
                continue
            for mode, host in (("trusted", "localhost"), ("unknown-ca", "localhost"), ("wrong-host", "127.0.0.1")):
                path = base / f"{kind}-{mode}"
                url = f"https://{host}:{peer.server_port}"
                dependency = f'{name}={{version="=0.1.0",registry="local"}}' if kind == "sparse" else f'git-crate={{git="{url}/git-crate"}}'
                project(path, "consumer", "[dependencies]\n" + dependency + "\n")
                ca = str(fixtures / "private-root.pem") if mode != "unknown-ca" else str(untrusted_ca)
                fetch(path, {"CARGO_REGISTRIES_LOCAL_INDEX": f"sparse+{url}/index/", "CARGO_HTTP_CAINFO": ca, "SSL_CERT_FILE": ca, "GIT_SSL_CAINFO": ca}, mode == "trusted", requests)
    finally:
        peer.shutdown()
        thread.join()
        peer.server_close()

    if args.transport not in ("all", "git-ssh"):
        return

    keys = base / "keys"
    keys.mkdir()
    for name in ("host", "wrong-host", "client"):
        run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(keys / name)])
    user = pwd.getpwuid(os.getuid()).pw_name
    sock = socket.socket()
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
    sock.close()
    config = base / "sshd_config"
    config.write_text(f"Port {port}\nListenAddress 127.0.0.1\nHostKey {keys / 'host'}\nPidFile {base / 'sshd.pid'}\nAuthorizedKeysFile {keys / 'client.pub'}\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nStrictModes no\nLogLevel VERBOSE\n")
    socket_root = Path.home() / ".s"
    if sys.platform == "darwin":
        socket_root.mkdir(mode=0o700, exist_ok=True)
    socket_dir = tempfile.TemporaryDirectory(prefix="cg-", dir=socket_root) if sys.platform == "darwin" else None
    agent_sock = (Path(socket_dir.name) if socket_dir else base) / "agent.sock"
    agent = None
    server = None
    try:
        agent = subprocess.Popen(["ssh-agent", "-D", "-a", str(agent_sock)], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        for _ in range(100):
            if agent_sock.exists():
                break
            threading.Event().wait(0.05)
        run(["ssh-add", str(keys / "client")], extra={"SSH_AUTH_SOCK": str(agent_sock)})
        server = subprocess.Popen(["/usr/sbin/sshd", "-D", "-e", "-f", str(config)], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        for _ in range(100):
            try:
                with socket.create_connection(("127.0.0.1", port), timeout=0.1):
                    break
            except OSError as exc:
                if server.poll() is not None:
                    assert server.stderr is not None
                    raise RuntimeError(server.stderr.read().decode()) from exc
                threading.Event().wait(0.05)
        ssh_dir = base / ".ssh"
        ssh_dir.mkdir(mode=0o700)
        def stop_server(process=server):
            process.terminate()
            process.wait(timeout=5)

        for mode in ("wrong-host-key", "trusted"):
            key = keys / ("host.pub" if mode == "trusted" else "wrong-host.pub")
            (ssh_dir / "known_hosts").write_text(f"[127.0.0.1]:{port} {key.read_text()}")
            path = base / f"git-ssh-{mode}"
            project(path, "consumer", f'[dependencies]\ngit-crate={{git="ssh://{user}@127.0.0.1:{port}{git_project}"}}\n')
            ssh_config = f"ssh -o UserKnownHostsFile={shlex.quote(str(ssh_dir / 'known_hosts'))} -o GlobalKnownHostsFile=/dev/null -o StrictHostKeyChecking=yes"
            fetch(path, {"SSH_AUTH_SOCK": str(agent_sock), "GIT_SSH_COMMAND": ssh_config}, mode == "trusted",
                  stop_peer=stop_server if mode == "trusted" else None)
    finally:
        def stop_process(process):
            if process is not None and process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()

        stop_process(server)
        stop_process(agent)
        if socket_dir is not None:
            socket_dir.cleanup()
    print(f"fixture: {base}", flush=True)


class Interrupted(Exception):
    def __init__(self, signum):
        self.signum = signum


def interrupt(signum, _frame):
    raise Interrupted(signum)


if __name__ == "__main__":
    for signum in (signal.SIGHUP, signal.SIGTERM):
        signal.signal(signum, interrupt)
    try:
        main()
    except (KeyboardInterrupt, Interrupted) as exc:
        signum = exc.signum if isinstance(exc, Interrupted) else signal.SIGINT
        print("interrupted; scratch fixture retained", file=sys.stderr)
        signal.signal(signum, signal.SIG_DFL)
        os.kill(os.getpid(), signum)
