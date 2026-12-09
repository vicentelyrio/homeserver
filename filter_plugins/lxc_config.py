"""Desired-state logic for Proxmox LXC containers managed with `pct`.

Pure functions, unit-tested in tests/test_lxc_config.py:

- lxc_merge(container, defaults)    -> container with defaults applied
- lxc_validate(containers, defaults, forbidden) -> list of error strings
- lxc_options(container)            -> {pct option: value} (no rootfs/unprivileged)
- lxc_create_argv(container, template_storage) -> argv for `pct create`
- lxc_parse_config(text)            -> {key: value} from `pct config` output
- lxc_diff(container, actual)       -> {argv, set, delete, grow, errors, warnings}
- lxc_idmap(ids)                    -> `lxc.idmap` lines passing host ids through
- lxc_conf_set_idmap(raw, lines)    -> raw /etc/pve/lxc/<vmid>.conf with those lines
- lxc_host_path(path, mounts)       -> host path behind a container path, or None
"""

import ipaddress
import posixpath
import re

SCALARS = ("hostname", "cores", "memory", "swap", "onboot", "nameserver",
           "searchdomain", "timezone")
SCALAR_DEFAULTS = {"onboot": "0"}
BOOL_SCALARS = ("onboot",)

# Per property-string family: sub-keys this repo owns (absent = default).
# Sub-keys outside this set that the live config has are kept on `pct set`
# (e.g. hwaddr, or firewall=1 set in the GUI).
FAMILIES = {
    "net": {"managed": {"name", "bridge", "ip", "gw", "tag"}, "defaults": {}},
    "mp": {"managed": {"mp", "ro"}, "defaults": {"ro": "0"}},
    "dev": {"managed": {"gid", "uid", "mode"}, "defaults": {}},
    "features": {
        "managed": {"nesting", "keyctl", "fuse", "mknod", "force_rw_sys", "mount"},
        "defaults": {"nesting": "0", "keyctl": "0", "fuse": "0", "mknod": "0",
                     "force_rw_sys": "0", "mount": ""},
    },
}
POSITIONAL_ALIASES = {"mp": "volume", "dev": "path"}
HOSTNAME_RE = re.compile(r"^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$")


def _family(key):
    m = re.match(r"^(net|mp|dev)\d+$", key)
    if m:
        return m.group(1)
    return "features" if key == "features" else None


def _norm(value):
    s = str(value).strip()
    low = s.lower()
    if low in ("true", "yes", "on"):
        return "1"
    if low in ("false", "no", "off"):
        return "0"
    return s


def _bool01(value):
    return "1" if _norm(value) in ("1",) else "0"


def _parse_prop(value, family):
    """'a,b=1,c=2' -> ('a', {'b': '1', 'c': '2'})."""
    positional = None
    pairs = {}
    alias = POSITIONAL_ALIASES.get(family)
    for part in str(value).split(","):
        part = part.strip()
        if not part:
            continue
        if "=" in part:
            k, v = part.split("=", 1)
            if alias and k == alias and positional is None:
                positional = v
            else:
                pairs[k] = v
        elif positional is None:
            positional = part
    return positional, pairs


def _render_prop(positional, pairs):
    parts = [positional] if positional is not None else []
    parts += ["%s=%s" % (k, v) for k, v in pairs.items()]
    return ",".join(parts)


def _size_gb(size):
    m = re.match(r"^(\d+(?:\.\d+)?)([KMGT]?)$", str(size).strip())
    if not m:
        return None
    n, unit = float(m.group(1)), m.group(2) or "G"
    return n * {"K": 1.0 / 1024 ** 2, "M": 1.0 / 1024, "G": 1, "T": 1024}[unit]


def _overlaps(a, b):
    a = a.rstrip("/") + "/"
    b = b.rstrip("/") + "/"
    return a.startswith(b) or b.startswith(a)


def lxc_merge(container, defaults=None):
    merged = dict(defaults or {})
    merged.update(container)
    merged.setdefault("mounts", [])
    merged.setdefault("devices", [])
    merged.setdefault("apps", [])
    merged.setdefault("features", [])
    merged.setdefault("unprivileged", True)
    merged.setdefault("onboot", True)
    merged.setdefault("start", True)
    merged.setdefault("ip_mode", "static")
    return merged


def lxc_validate(containers, defaults=None, forbidden=None):
    errors = []
    forbidden = [f for f in (forbidden or []) if f]
    seen = {"vmid": {}, "hostname": {}, "ip": {}}
    for raw in containers or []:
        c = lxc_merge(raw, defaults)
        name = c.get("hostname", "?")
        where = "container %s (vmid %s)" % (name, c.get("vmid"))

        try:
            vmid = int(c.get("vmid"))
            if vmid < 100:
                errors.append("%s: vmid must be >= 100" % where)
        except (TypeError, ValueError):
            errors.append("%s: vmid must be an integer" % where)
            vmid = None
        if not HOSTNAME_RE.match(str(c.get("hostname", ""))):
            errors.append("%s: hostname must be a lowercase DNS label" % where)
        for key, value in (("vmid", vmid), ("hostname", c.get("hostname"))):
            if value is not None and value in seen[key]:
                errors.append("%s: duplicate %s (also %s)" % (where, key, seen[key][value]))
            seen[key][value] = name

        for key in ("ostemplate", "storage", "bridge", "disk", "cores", "memory"):
            if c.get(key) in (None, ""):
                errors.append("%s: `%s` is not set (here or in lxc_defaults)" % (where, key))
        if c.get("disk") not in (None, "") and _size_gb(c["disk"]) is None:
            errors.append("%s: disk must be a size in GiB, e.g. 8" % where)

        if c["ip_mode"] == "static":
            try:
                iface = ipaddress.ip_interface(str(c.get("ip")))
                if "/" not in str(c.get("ip")):
                    raise ValueError
                if str(iface.ip) in seen["ip"]:
                    errors.append("%s: duplicate ip (also %s)" % (where, seen["ip"][str(iface.ip)]))
                seen["ip"][str(iface.ip)] = name
            except ValueError:
                errors.append("%s: ip must be an address with prefix, e.g. 192.0.2.20/24" % where)
            if not c.get("gateway"):
                errors.append("%s: static ip_mode needs a gateway" % where)
        elif c["ip_mode"] != "dhcp":
            errors.append("%s: ip_mode must be static or dhcp" % where)

        if not isinstance(c["apps"], list):
            errors.append("%s: apps must be a list" % where)

        dsts = set()
        for m in c["mounts"]:
            src, dst = str(m.get("src", "")), str(m.get("dst", ""))
            if not src.startswith("/") or not dst.startswith("/"):
                errors.append("%s: mount src and dst must be absolute (%s -> %s)" % (where, src, dst))
                continue
            if posixpath.normpath(src) != src.rstrip("/") or ".." in src.split("/"):
                errors.append("%s: mount src must be a normalised path: %s" % (where, src))
            if dst in dsts:
                errors.append("%s: two mounts target %s" % (where, dst))
            dsts.add(dst)
            for f in forbidden:
                if _overlaps(src, f):
                    errors.append("%s: mount src %s overlaps protected path %s" % (where, src, f))
        for d in c["devices"]:
            if not str(d.get("path", "")).startswith("/dev/"):
                errors.append("%s: device path must be under /dev/: %s" % (where, d.get("path")))
        for i in c.get("idmap") or []:
            if not isinstance(i, int) or isinstance(i, bool) or not 0 < i < 65536:
                errors.append("%s: idmap entries must be ids between 1 and 65535: %r" % (where, i))
        if c.get("idmap") and not _bool01(c.get("unprivileged", True)) == "1":
            errors.append("%s: idmap only applies to unprivileged containers" % where)
    return errors


def lxc_options(c):
    """Options passed to `pct create` and compared on later runs."""
    opts = {
        "hostname": c["hostname"],
        "cores": str(c["cores"]),
        "memory": str(c["memory"]),
        "swap": str(c.get("swap", 512)),
        "onboot": _bool01(c.get("onboot", True)),
    }
    for key in ("nameserver", "searchdomain", "timezone"):
        if c.get(key):
            opts[key] = str(c[key])

    net = {"name": "eth0", "bridge": c["bridge"]}
    if c.get("ip_mode", "static") == "dhcp":
        net["ip"] = "dhcp"
    else:
        net["ip"] = str(c["ip"])
        net["gw"] = str(c["gateway"])
    if c.get("vlan_tag") not in (None, ""):
        net["tag"] = str(c["vlan_tag"])
    opts["net0"] = _render_prop(None, net)

    if c.get("features"):
        opts["features"] = ",".join(str(f) for f in c["features"])
    for i, m in enumerate(c.get("mounts", [])):
        pairs = {"mp": m["dst"]}
        if m.get("ro"):
            pairs["ro"] = "1"
        opts["mp%d" % i] = _render_prop(m["src"], pairs)
    for i, d in enumerate(c.get("devices", [])):
        pairs = {}
        for k in ("gid", "uid", "mode"):
            if d.get(k) not in (None, ""):
                pairs[k] = str(d[k])
        opts["dev%d" % i] = _render_prop(d["path"], pairs)
    return opts


def lxc_create_argv(c, template_storage="local"):
    argv = ["pct", "create", str(c["vmid"]),
            "%s:vztmpl/%s" % (template_storage, c["ostemplate"]),
            "--rootfs", "%s:%s" % (c["storage"], int(_size_gb(c["disk"]))),
            "--unprivileged", _bool01(c.get("unprivileged", True))]
    for k, v in lxc_options(c).items():
        argv += ["--" + k, v]
    return argv


def lxc_parse_config(text):
    cfg = {}
    for line in str(text).splitlines():
        if not line or line.startswith("#"):
            continue
        if line.startswith("["):  # snapshot / pending sections follow
            break
        if ": " in line:
            k, v = line.split(": ", 1)
            cfg[k.strip()] = v.strip()
    return cfg


def _same(key, desired, actual):
    fam = _family(key)
    if fam is None:
        default = SCALAR_DEFAULTS.get(key, "")
        a = actual if actual is not None else default
        if key in BOOL_SCALARS:
            return _bool01(desired) == _bool01(a)
        return _norm(desired) == _norm(a)
    if actual is None:
        return False
    dpos, dpairs = _parse_prop(desired, fam)
    apos, apairs = _parse_prop(actual, fam)
    if (dpos or "") != (apos or ""):
        return False
    rules = FAMILIES[fam]
    for k in rules["managed"] | set(dpairs):
        d = dpairs.get(k, rules["defaults"].get(k, ""))
        a = apairs.get(k, rules["defaults"].get(k, ""))
        if _norm(d) != _norm(a):
            return False
    return True


def _merge_unmanaged(key, desired, actual):
    """Keep sub-keys the repo doesn't manage (hwaddr, firewall, ...)."""
    fam = _family(key)
    if fam is None or actual is None:
        return desired
    dpos, dpairs = _parse_prop(desired, fam)
    apos, apairs = _parse_prop(actual, fam)
    if (dpos or "") != (apos or ""):
        return desired
    merged = dict(dpairs)
    for k, v in apairs.items():
        if k not in FAMILIES[fam]["managed"] and k not in merged:
            merged[k] = v
    return _render_prop(dpos, merged)


def lxc_diff(c, actual):
    result = {"set": {}, "delete": [], "grow": None, "errors": [], "warnings": [],
              "argv": [], "resize_argv": []}
    desired = lxc_options(c)

    if _bool01(c.get("unprivileged", True)) != _bool01(actual.get("unprivileged", "0")):
        result["errors"].append(
            "unprivileged differs from the live container; it cannot be changed "
            "in place (recreate the container)")

    for key, value in desired.items():
        if not _same(key, value, actual.get(key)):
            result["set"][key] = _merge_unmanaged(key, value, actual.get(key))

    for key in sorted(actual):
        fam = _family(key)
        if key in desired or fam not in ("mp", "dev"):
            continue
        pos, _ = _parse_prop(actual[key], fam)
        if fam == "dev" or (pos or "").startswith("/"):
            result["delete"].append(key)  # bind mounts and devices only
        else:
            result["warnings"].append("%s is a storage volume; left alone" % key)

    if "rootfs" in actual:
        _, pairs = _parse_prop(actual["rootfs"], "mp")
        have = _size_gb(pairs.get("size", ""))
        want = _size_gb(c["disk"])
        if have is not None and want is not None:
            if want > have + 0.001:
                result["grow"] = "%dG" % int(want)
            elif want < have - 0.001:
                result["warnings"].append(
                    "rootfs is %sG, larger than disk=%s; shrinking is not supported"
                    % (("%g" % have), c["disk"]))

    if result["set"] or result["delete"]:
        argv = ["pct", "set", str(c["vmid"])]
        for k, v in result["set"].items():
            argv += ["--" + k, v]
        if result["delete"]:
            argv += ["--delete", ",".join(result["delete"])]
        result["argv"] = argv
    if result["grow"]:
        result["resize_argv"] = ["pct", "resize", str(c["vmid"]), "rootfs", result["grow"]]
    return result


def lxc_idmap(ids, shift=100000, size=65536):
    """Map each id N (uid and gid) to host N; everything else is shifted."""
    ids = sorted(set(int(i) for i in (ids or [])))
    if not ids:
        return []
    lines = []
    for kind in ("u", "g"):
        cur = 0
        for n in ids:
            if n > cur:
                lines.append("%s %d %d %d" % (kind, cur, shift + cur, n - cur))
            lines.append("%s %d %d 1" % (kind, n, n))
            cur = n + 1
        if cur < size:
            lines.append("%s %d %d %d" % (kind, cur, shift + cur, size - cur))
    return ["lxc.idmap: " + line for line in lines]


def lxc_conf_set_idmap(raw, lines):
    """Replace the lxc.idmap lines of the main section; snapshots untouched."""
    text = str(raw)
    split = re.search(r"(?m)^\[", text)
    main, rest = (text[:split.start()], text[split.start():]) if split else (text, "")
    kept = [ln for ln in main.rstrip("\n").split("\n") if ln and not ln.startswith("lxc.idmap")]
    main = "\n".join(kept + list(lines)) + "\n"
    return main + ("\n" + rest if rest else "")


def lxc_host_path(path, mounts):
    """Host path behind container `path`, via the longest matching mount dst."""
    path = posixpath.normpath(str(path))
    best = None
    for m in mounts or []:
        dst = posixpath.normpath(str(m["dst"]))
        if path == dst or path.startswith(dst.rstrip("/") + "/"):
            if best is None or len(dst) > len(posixpath.normpath(str(best["dst"]))):
                best = m
    if best is None:
        return None
    rel = posixpath.relpath(path, posixpath.normpath(str(best["dst"])))
    return posixpath.normpath(posixpath.join(str(best["src"]), rel))


def lxc_paths_overlap(a, b):
    """True if a and b are the same path or one contains the other."""
    return _overlaps(str(a), str(b))


class FilterModule(object):
    def filters(self):
        return {
            "lxc_merge": lxc_merge,
            "lxc_validate": lxc_validate,
            "lxc_options": lxc_options,
            "lxc_create_argv": lxc_create_argv,
            "lxc_parse_config": lxc_parse_config,
            "lxc_diff": lxc_diff,
            "lxc_idmap": lxc_idmap,
            "lxc_conf_set_idmap": lxc_conf_set_idmap,
            "lxc_host_path": lxc_host_path,
            "lxc_paths_overlap": lxc_paths_overlap,
        }
