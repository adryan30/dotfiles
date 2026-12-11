#!/usr/bin/env python3
"""Fast parallel network health probe for Noctalia net-health plugin.

Modes:
  quick  - Gateway + external IPv4 ping burst, 4 UDP DNS probes, systemd-resolved stats (~1-2s).
  full   - Everything in quick + TTL 1..8 hop discovery, per-hop 15-pkt loss, IPv6, and curl timings (~4-8s).
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import random
import re
import subprocess
import time

LOSS_RE = re.compile(r"(\d+(?:\.\d+)?)%\s+packet loss")
RTT_RE = re.compile(r"=\s*[\d.]+/([\d.]+)/([\d.]+)/([\d.]+)\s*ms")
FROM_IP_RE = re.compile(r"[Ff]rom\s+([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)")


def run_cmd(cmd, timeout=5.0):
    try:
        proc = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=timeout,
        )
        return proc.returncode, proc.stdout, proc.stderr
    except subprocess.TimeoutExpired as exc:
        out = exc.stdout.decode() if isinstance(exc.stdout, bytes) else (exc.stdout or "")
        err = exc.stderr.decode() if isinstance(exc.stderr, bytes) else (exc.stderr or "")
        return -1, out, err or "timeout"
    except FileNotFoundError:
        return -2, "", f"command not found: {cmd[0]}"


def detect_default_route():
    rc, out, _ = run_cmd(["ip", "-4", "route", "show", "default"], timeout=2.0)
    gw = ""
    iface = ""
    if rc == 0:
        for line in out.splitlines():
            parts = line.split()
            if "via" in parts:
                idx = parts.index("via")
                if idx + 1 < len(parts):
                    gw = parts[idx + 1]
            if "dev" in parts:
                idx = parts.index("dev")
                if idx + 1 < len(parts):
                    iface = parts[idx + 1]
            if gw or iface:
                break
    return gw, iface


def ping_host(host, count=8, interval=0.1, ipv6=False):
    if not host:
        return {"host": "", "loss": 100.0, "rtt_ms": None, "ok": False}
    flag = "-6" if ipv6 else "-4"
    timeout = max(3.0, count * interval + 2.5)
    rc, out, _ = run_cmd(
        ["ping", flag, "-n", "-c", str(count), "-i", str(interval), "-W", "1", "-q", host],
        timeout=timeout,
    )
    loss = 100.0
    m_loss = LOSS_RE.search(out)
    if m_loss:
        loss = round(float(m_loss.group(1)), 1)
    rtt = None
    m_rtt = RTT_RE.search(out)
    if m_rtt:
        rtt = round(float(m_rtt.group(1)), 1)
    return {
        "host": host,
        "loss": loss,
        "rtt_ms": rtt,
        "ok": rtt is not None and loss < 100.0,
    }


def dns_udp_probe(server, queries=4):
    def one(i):
        qname = f"nh-{random.randint(10000, 99999)}-{i}.example.com"
        rc, out, _ = run_cmd(
            ["dig", "+time=1", "+tries=1", f"@{server}", qname, "A"],
            timeout=2.0,
        )
        if rc == 0 and "Query time:" in out:
            m = re.search(r"Query time:\s*(\d+)\s*msec", out)
            return True, int(m.group(1)) if m else None
        return False, None

    with ThreadPoolExecutor(max_workers=queries) as pool:
        results = list(pool.map(one, range(queries)))
    ok = sum(1 for success, _ in results if success)
    times = [ms for success, ms in results if success and ms is not None]
    avg_ms = round(sum(times) / len(times), 1) if times else None
    return {
        "server": server,
        "ok": ok,
        "total": queries,
        "fail": queries - ok,
        "avg_ms": avg_ms,
    }


def resolved_status():
    current_dns = ""
    rc, out, _ = run_cmd(["resolvectl", "--no-ask-password", "status"], timeout=2.0)
    if rc == 0:
        m_cur = re.search(r"Current DNS Server:\s*(\S+)", out)
        if m_cur:
            current_dns = m_cur.group(1)
    retrans = None
    try:
        with open("/proc/net/snmp", "r", encoding="utf-8") as fh:
            lines = fh.readlines()
        for i in range(0, len(lines) - 1, 2):
            if lines[i].startswith("Tcp:") and lines[i + 1].startswith("Tcp:"):
                keys = lines[i].split()[1:]
                vals = lines[i + 1].split()[1:]
                if "RetransSegs" in keys:
                    retrans = int(vals[keys.index("RetransSegs")])
                break
    except OSError:
        pass
    return {
        "current_dns": current_dns,
        "tcp_retrans": retrans,
    }


def discover_hops(target, max_ttl=8):
    def probe_ttl(ttl):
        _, out, _ = run_cmd(
            ["ping", "-4", "-n", "-c", "1", "-W", "1", "-t", str(ttl), target],
            timeout=2.0,
        )
        m = FROM_IP_RE.search(out)
        return ttl, (m.group(1) if m else None)

    with ThreadPoolExecutor(max_workers=max_ttl) as pool:
        raw = list(pool.map(probe_ttl, range(1, max_ttl + 1)))

    hops = []
    seen = set()
    for ttl, ip in sorted(raw, key=lambda x: x[0]):
        if not ip or ip == target or ip in seen:
            continue
        seen.add(ip)
        hops.append({"ttl": ttl, "ip": ip})
    return hops


def reverse_dns(ip):
    if ip.startswith(("192.168.", "10.", "100.64.", "100.122.", "172.16.")):
        return ""
    rc, out, _ = run_cmd(["dig", "+short", "+time=1", "+tries=1", "-x", ip], timeout=1.8)
    if rc == 0:
        line = out.strip().splitlines()[0] if out.strip() else ""
        return line.rstrip(".")
    return ""


def curl_site(url, max_time=6):
    fmt = "%{http_code}|%{time_namelookup}|%{time_connect}|%{time_appconnect}|%{time_total}|%{remote_ip}"
    rc, out, _ = run_cmd(
        ["curl", "-sS", "-o", "/dev/null", "-w", fmt, "--max-time", str(max_time), url],
        timeout=max_time + 1.5,
    )
    parts = out.strip().split("|")
    code = parts[0] if len(parts) > 0 else "000"
    dns_s = float(parts[1]) if len(parts) > 1 and parts[1] else 0.0
    conn_s = float(parts[2]) if len(parts) > 2 and parts[2] else 0.0
    tls_s = float(parts[3]) if len(parts) > 3 and parts[3] else 0.0
    tot_s = float(parts[4]) if len(parts) > 4 and parts[4] else 0.0
    ip = parts[5] if len(parts) > 5 else ""
    ok = rc == 0 and code != "000"
    return {
        "url": url.replace("https://", ""),
        "ok": ok,
        "code": code,
        "dns_ms": round(dns_s * 1000),
        "conn_ms": round(max(0.0, conn_s - dns_s) * 1000),
        "tls_ms": round(max(0.0, tls_s - conn_s) * 1000) if tls_s > conn_s else 0,
        "total_ms": round(tot_s * 1000),
        "ip": ip,
    }


def pick_external(primary, fallback):
    """Choose the healthier of two independent IPv4 targets so a single
    unreachable/rate-limited endpoint (e.g. ISP peering drop to 1.1.1.1) does
    not falsely mark the entire connection offline or degraded."""
    if not fallback or not fallback.get("host") or fallback["host"] == primary["host"]:
        return primary, ""

    p_loss = primary["loss"]
    f_loss = fallback["loss"]

    if p_loss <= f_loss:
        best, other = primary, fallback
    else:
        best, other = fallback, primary

    note = ""
    if best["loss"] == 0.0 and other["loss"] > 0.0:
        if other["loss"] >= 100.0:
            note = f"{other['host']} unreachable (fallback {best['host']} ok)"
        else:
            note = f"{other['host']} {other['loss']:.0f}% loss ({best['host']} 0%)"
    return best, note


def classify(gw_res, ext_res, dns_res, warn_rtt_ms):
    if not gw_res["host"] or gw_res["loss"] >= 100.0:
        return "offline"
    if gw_res["loss"] > 0.0:
        return "lan_loss"
    if ext_res["loss"] >= 100.0:
        if dns_res and dns_res.get("ok", 0) > 0:
            return "wan_loss"
        return "offline"
    if ext_res["loss"] > 0.0:
        return "wan_loss"
    if dns_res and dns_res["fail"] > 0 and dns_res["fail"] >= max(1, dns_res["total"] // 2):
        return "dns_error"
    if ext_res["rtt_ms"] is not None and ext_res["rtt_ms"] >= warn_rtt_ms:
        return "high_latency"
    return "ok"


def run_quick(args):
    gw, iface = detect_default_route()
    with ThreadPoolExecutor(max_workers=5) as pool:
        f_gw = pool.submit(ping_host, gw, args.count, 0.1, False)
        f_ext1 = pool.submit(ping_host, args.target_v4, args.count, 0.1, False)
        f_ext2 = pool.submit(ping_host, args.target_v4_fallback, args.count, 0.1, False)
        f_dns = pool.submit(dns_udp_probe, args.target_v4 or "8.8.8.8", 4)
        f_res = pool.submit(resolved_status)

        gw_res = f_gw.result()
        ext1 = f_ext1.result()
        ext2 = f_ext2.result()
        dns_res = f_dns.result()
        res_stats = f_res.result()

    ext_best, ext_note = pick_external(ext1, ext2)
    status = classify(gw_res, ext_best, dns_res, args.warn_rtt)
    return {
        "mode": "quick",
        "timestamp": int(time.time()),
        "iface": iface or "none",
        "status": status,
        "gateway": gw_res,
        "external": ext_best,
        "external_note": ext_note,
        "dns": dns_res,
        "resolved": res_stats,
    }


def run_full(args):
    gw, iface = detect_default_route()
    hops_raw = discover_hops(args.target_v4, max_ttl=8)
    # Always include gateway at ttl=1 if discovered didn't catch it
    if gw and not any(h["ip"] == gw for h in hops_raw):
        hops_raw.insert(0, {"ttl": 1, "ip": gw})

    hop_count = max(12, args.count)
    with ThreadPoolExecutor(max_workers=20) as pool:
        f_hop_pings = [pool.submit(ping_host, h["ip"], hop_count, 0.1, False) for h in hops_raw]
        f_hop_rdns = [pool.submit(reverse_dns, h["ip"]) for h in hops_raw]
        f_ext_v4 = pool.submit(ping_host, args.target_v4, hop_count, 0.1, False)
        f_fb_v4 = pool.submit(ping_host, args.target_v4_fallback, hop_count, 0.1, False)
        f_ext_v6 = pool.submit(ping_host, args.target_v6, hop_count, 0.1, True)
        alt_v6 = "2606:4700:4700::1111" if args.target_v6 != "2606:4700:4700::1111" else "2001:4860:4860::8888"
        f_alt_v6 = pool.submit(ping_host, alt_v6, hop_count, 0.1, True)
        f_dns_primary = pool.submit(dns_udp_probe, args.target_v4 or "8.8.8.8", 6)
        f_dns_secondary = pool.submit(dns_udp_probe, args.target_v4_fallback or "9.9.9.9", 6)
        f_res = pool.submit(resolved_status)
        urls = ["https://www.google.com", "https://github.com", "https://www.cloudflare.com"]
        f_web = [pool.submit(curl_site, u, 6) for u in urls]

        hops = []
        for h, f_p, f_r in zip(hops_raw, f_hop_pings, f_hop_rdns):
            p = f_p.result()
            rdns = f_r.result()
            role = "router" if h["ip"] == gw else ("isp_cgnat" if h["ip"].startswith("100.") else "transit")
            hops.append({
                "ttl": h["ttl"],
                "ip": h["ip"],
                "host": rdns,
                "role": role,
                "loss": p["loss"],
                "rtt_ms": p["rtt_ms"],
            })

        ext_v4 = f_ext_v4.result()
        fb_v4 = f_fb_v4.result()
        ext_v6 = f_ext_v6.result()
        alt_v6_res = f_alt_v6.result()
        dns_primary = f_dns_primary.result()
        dns_secondary = f_dns_secondary.result()
        res_stats = f_res.result()
        web = [f.result() for f in f_web]

    gw_entry = next((h for h in hops if h["ip"] == gw), None)
    gw_res = {
        "host": gw,
        "loss": gw_entry["loss"] if gw_entry else 100.0,
        "rtt_ms": gw_entry["rtt_ms"] if gw_entry else None,
        "ok": bool(gw_entry and gw_entry["loss"] < 100.0),
    }

    ext_best, ext_note = pick_external(ext_v4, fb_v4)

    # Only blame an intermediate hop when end-to-end loss actually exists
    # (intermediate routers often ICMP rate-limit replies while forwarding cleanly).
    first_bad = None
    if gw_res["loss"] > 0.0 or ext_best["loss"] > 0.0:
        for h in hops:
            if h["loss"] > 0.0:
                first_bad = {"ttl": h["ttl"], "ip": h["ip"], "loss": h["loss"], "host": h["host"]}
                break

    status = classify(gw_res, ext_best, dns_primary, args.warn_rtt)
    return {
        "mode": "full",
        "timestamp": int(time.time()),
        "iface": iface or "none",
        "status": status,
        "gateway": gw_res,
        "external": ext_best,
        "external_note": ext_note,
        "dns": dns_primary,
        "dns_cf": dns_secondary,
        "resolved": res_stats,
        "hops": hops,
        "first_bad_hop": first_bad,
        "destinations": [
            {"label": f"IPv4 {args.target_v4}", "ip": args.target_v4, "loss": ext_v4["loss"], "rtt_ms": ext_v4["rtt_ms"]},
            {"label": f"IPv4 {args.target_v4_fallback}", "ip": args.target_v4_fallback, "loss": fb_v4["loss"], "rtt_ms": fb_v4["rtt_ms"]},
            {"label": f"IPv6 {args.target_v6}", "ip": args.target_v6, "loss": ext_v6["loss"], "rtt_ms": ext_v6["rtt_ms"]},
            {"label": f"IPv6 {alt_v6}", "ip": alt_v6, "loss": alt_v6_res["loss"], "rtt_ms": alt_v6_res["rtt_ms"]},
        ],
        "web": web,
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["quick", "full"])
    parser.add_argument("--target-v4", default="8.8.8.8")
    parser.add_argument("--target-v4-fallback", default="9.9.9.9")
    parser.add_argument("--target-v6", default="2001:4860:4860::8888")
    parser.add_argument("--count", type=int, default=8)
    parser.add_argument("--warn-rtt", type=int, default=150)
    args = parser.parse_args()

    result = run_quick(args) if args.mode == "quick" else run_full(args)
    print(json.dumps(result, separators=(",", ":")))


if __name__ == "__main__":
    main()
