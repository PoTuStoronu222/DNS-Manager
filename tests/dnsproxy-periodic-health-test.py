#!/usr/bin/env python3
"""Exercise the check-only worker with real loopback UDP/TCP sockets, no OpenWrt or WAN."""
import fcntl
import os
from pathlib import Path
import socket
import socketserver
import struct
import subprocess
import sys
import tempfile
import threading

WORKER = Path(__file__).resolve().parents[1] / "libexec/dns-manager-dnsproxy-health.sh"


def answer(raw, flags=0x8180, ip="192.0.2.17"):
    if len(raw) < 16:
        raise ValueError("short DNS query")
    return (raw[:2] + struct.pack("!5H", flags, 1, 1, 0, 0) + raw[12:]
            + b"\xc0\x0c" + struct.pack("!2HIH", 1, 1, 30, 4)
            + socket.inet_aton(ip))


def readn(sock, size):
    out = b""
    while len(out) < size:
        chunk = sock.recv(size - len(out))
        if not chunk:
            raise ConnectionError
        out += chunk
    return out


class UDP(socketserver.BaseRequestHandler):
    def handle(self):
        raw, sock = self.request
        sock.sendto(answer(raw), self.client_address)


class TCP(socketserver.BaseRequestHandler):
    def handle(self):
        self.request.settimeout(1)
        size = struct.unpack("!H", readn(self.request, 2))[0]
        raw = readn(self.request, size)
        flags = self.server.response_flags
        out = answer(raw, flags)
        self.request.sendall(struct.pack("!H", len(out)) + out)


def fixture():
    servers = []
    started = []
    try:
        for i in range(2):
            tcp = socketserver.TCPServer(("127.0.0.1", 0), TCP)
            tcp.response_flags = 0x8180
            udp = socketserver.UDPServer(tcp.server_address, UDP)
            servers.extend((tcp, udp))
        for srv in servers:
            threading.Thread(target=srv.serve_forever, daemon=True).start()
            started.append(srv)
        print(servers[0].server_address[1], servers[2].server_address[1], flush=True)
        for line in sys.stdin:
            if line.strip() == "router-fail":
                servers[2].response_flags = 0x8185
            elif line.strip() == "router-ok":
                servers[2].response_flags = 0x8180
            elif line.strip() == "quit":
                break
            print("ok", flush=True)
    finally:
        for srv in started:
            srv.shutdown()
        for srv in servers:
            srv.server_close()


def fqdn_wire(name):
    return b"".join(bytes((len(label),)) + label.encode("ascii") for label in name.split(".")) + b"\0"


def shim(command, args):
    root = Path(os.environ["HEALTH_FIXTURE"])
    if command == "uci":
        assert args[0:2] == ["-q", "get"] and len(args) == 3, args
        key = args[2]
        names = {
            "dns-manager.global.active_engine": "engine",
            "dhcp.@dnsmasq[0].server": "router",
            "dhcp.@dnsmasq[0].noresolv": "noresolv",
        }
        print((root / names[key]).read_text().strip())
        return
    if command == "ubus":
        assert args == ["-t", "3", "call", "service", "list", '{"name":"dns-manager-dnsproxy"}']
        print((root / "pid").read_text().strip())
        return
    if command == "jsonfilter":
        assert args == ["-e", "@['dns-manager-dnsproxy'].instances.manager.pid"], args
        print(int(sys.stdin.read()))
        return
    assert command == "dig", command
    assert args[:5] == ["-r", "+nosearch", "+noedns", "+time=2", "+tries=1"], args
    i = args.index("@127.0.0.1")
    transport = args[5:i]
    assert transport in (["+tcp"], ["+notcp", "+ignore"]), args
    _, flag, port, name, typ = args[i:]
    assert (flag, typ) == ("-p", "A"), args
    port = int(port)
    address = ("127.0.0.1", port)
    raw = struct.pack("!6H", 0x5151, 0x0100, 1, 0, 0, 0) + fqdn_wire(name) + struct.pack("!HH", 1, 1)
    if transport == ["+tcp"]:
        with socket.create_connection(address, timeout=1) as sock:
            sock.sendall(struct.pack("!H", len(raw)) + raw)
            size = struct.unpack("!H", readn(sock, 2))[0]
            response = readn(sock, size)
    else:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.settimeout(1)
            sock.connect(address)
            sock.send(raw)
            response = sock.recv(2048)
    assert response[:2] == raw[:2]
    flags = struct.unpack("!H", response[2:4])[0]
    status = {0: "NOERROR", 5: "REFUSED"}[flags & 15]
    print(f";; ->>HEADER<<- opcode: QUERY, status: {status}, id: 20817")
    print(f";; flags: qr rd ra{' tc' if flags & 0x0200 else ''}; QUERY: 1, ANSWER: 1")
    print(f"{name}. 30 IN A {socket.inet_ntoa(response[-4:])}")
    if (root / "change-revision").exists():
        (root / "config/dnsproxy.pool").write_text("mode|parallel\n")


def check():
    with tempfile.TemporaryDirectory(prefix="dnsproxy-health-test.") as work:
        root = Path(work)
        config = root / "config"
        config.mkdir()
        (config / "dnscrypt-engine").write_text("dnsproxy\n")
        pool = config / "dnsproxy.pool"
        pool.write_text("mode|load_balance\n")
        (root / "engine").write_text("dnsproxy\n")
        (root / "noresolv").write_text("1\n")
        bin_dir = root / "bin"
        bin_dir.mkdir()
        fixture_process = subprocess.Popen(
            [sys.executable, __file__, "fixture"], text=True,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        )
        try:
            proxy_port, router_port = fixture_process.stdout.readline().strip().split()
            (root / "pid").write_text(str(fixture_process.pid))
            (root / "router").write_text(f"127.0.0.1#{proxy_port} /regional.example/127.0.0.1#15355")
            for command in ("uci", "ubus", "jsonfilter", "dig"):
                path = bin_dir / command
                path.write_text(f"#!/bin/sh\nexec '{sys.executable}' '{__file__}' '{command}' \"$@\"\n")
                path.chmod(0o700)
            runtime = root / "runtime"
            env = dict(os.environ, PATH=f"{bin_dir}:{os.environ['PATH']}", HEALTH_FIXTURE=work,
                       DNS_MANAGER_DNSPROXY_HEALTH_RUNTIME=str(runtime),
                       DNS_MANAGER_DNSPROXY_HEALTH_CONFIG=str(config),
                       DNS_MANAGER_DNSPROXY_HEALTH_BIN=str(Path(sys.executable).resolve()),
                       DNS_MANAGER_DNSPROXY_HEALTH_PROXY_PORT=proxy_port,
                       DNS_MANAGER_DNSPROXY_HEALTH_ROUTER_PORT=router_port,
                       DNS_MANAGER_DNSPROXY_HEALTH_MUTATION_LOCK=str(root / "mutation.lock"))

            def run(args=(), expected=0, **overrides):
                p = subprocess.run(["sh", WORKER, *args], env=dict(env, **overrides),
                                   text=True, capture_output=True, timeout=18)
                assert p.returncode == expected, (args, p.returncode, p.stdout, p.stderr)
                return p.stdout

            def state():
                return dict(line.split("=", 1) for line in run(["status"]).splitlines())

            def set_fixture(action):
                fixture_process.stdin.write(action + "\n")
                fixture_process.stdin.flush()
                assert fixture_process.stdout.readline() == "ok\n"

            run()
            status = state()
            assert status["result"] == "ok" and status["reason"] == "none", status
            assert all(status[key] == "ok" for key in ("proxy_udp", "proxy_tcp", "router_udp", "router_tcp"))
            assert len(status["revision"]) == 64 and int(status["checked_at"]) > 0
            record = runtime / "dnsproxy-health.state"
            assert record.stat().st_mode & 0o777 == 0o600
            first_record = record.read_bytes()
            with (runtime / "dnsproxy-health.lock").open("a") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                run(expected=75)
            assert record.read_bytes() == first_record
            (root / "mutation.lock").mkdir()
            run(expected=75)
            (root / "mutation.lock").rmdir()
            set_fixture("router-fail")
            run(expected=1)
            status = state()
            assert (status["reason"], status["router_udp"], status["router_tcp"]) == ("router", "ok", "failed"), status
            set_fixture("router-ok")
            (root / "router").write_text(f"127.0.0.1#{proxy_port} 1.1.1.1")
            run(expected=1)
            assert state()["reason"] == "route"
            (root / "router").write_text(f"127.0.0.1#{proxy_port}")
            run(expected=1, DNS_MANAGER_DNSPROXY_HEALTH_BIN="/bin/sh")
            assert state()["reason"] == "service"
            first_record = record.read_bytes()
            (root / "change-revision").touch()
            run(expected=75)
            assert record.read_bytes() == first_record and run(["status"]) == ""
            (root / "change-revision").unlink()
            (root / "engine").write_text("dnscrypt-proxy2")
            run(["check"], expected=2)
            run()
            assert record.read_bytes() == first_record and run(["status"]) == ""
            assert sorted(p.name for p in runtime.iterdir()) == ["dnsproxy-health.lock", "dnsproxy-health.state"]
            print("dnsproxy health: real UDP+TCP, ownership, failure, stale and lock checks passed")
        finally:
            fixture_process.stdin.write("quit\n")
            fixture_process.stdin.flush()
            fixture_process.wait(timeout=5)


if __name__ == "__main__":
    if len(sys.argv) > 1:
        if sys.argv[1] == "fixture":
            fixture()
        else:
            shim(sys.argv[1], sys.argv[2:])
    else:
        check()
