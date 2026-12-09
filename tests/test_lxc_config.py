"""Unit tests for filter_plugins/lxc_config.py (no Proxmox needed).

Run: python3 -m unittest discover -s tests -p 'test_*.py'
"""

import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "filter_plugins"))

import lxc_config as L  # noqa: E402

DEFAULTS = {
    "ostemplate": "debian-13-standard_13.6-1_amd64.tar.zst",
    "storage": "local-lvm",
    "bridge": "vmbr0",
    "gateway": "192.0.2.1",
    "features": ["nesting=1"],
    "swap": 512,
    "timezone": "host",
}
CT = {
    "vmid": 101, "hostname": "media", "ip": "192.0.2.21/24", "cores": 4,
    "memory": 4096, "disk": 16,
    "mounts": [{"src": "/srv/data/appdata/plex", "dst": "/opt/plex/config"},
               {"src": "/srv/media", "dst": "/media", "ro": True}],
    "devices": [{"path": "/dev/dri/renderD128", "gid": 104}],
    "apps": ["plex"],
}
FORBIDDEN = ["/srv/data/backups", "/etc", "/root"]

# What `pct config 101` prints after `pct create` with the options above.
LIVE = """arch: amd64
cores: 4
dev0: /dev/dri/renderD128,gid=104
features: nesting=1
hostname: media
memory: 4096
mp0: /srv/data/appdata/plex,mp=/opt/plex/config
mp1: /srv/media,mp=/media,ro=1
net0: name=eth0,bridge=vmbr0,gw=192.0.2.1,hwaddr=BC:24:11:AA:BB:CC,ip=192.0.2.21/24,type=veth
onboot: 1
ostype: debian
rootfs: local-lvm:vm-101-disk-0,size=16G
swap: 512
timezone: host
unprivileged: 1
"""


def ct(**over):
    c = dict(CT)
    c.update(over)
    return L.lxc_merge(c, DEFAULTS)


class Validate(unittest.TestCase):
    def test_example_is_valid(self):
        self.assertEqual(L.lxc_validate([CT], DEFAULTS, FORBIDDEN), [])

    def assertRefused(self, containers, needle):
        errors = L.lxc_validate(containers, DEFAULTS, FORBIDDEN)
        self.assertTrue(any(needle in e for e in errors), errors)

    def test_duplicates(self):
        self.assertRefused([CT, dict(CT, hostname="other", ip="192.0.2.99/24")], "duplicate vmid")
        self.assertRefused([CT, dict(CT, vmid=102, ip="192.0.2.99/24")], "duplicate hostname")
        self.assertRefused([CT, dict(CT, vmid=102, hostname="other")], "duplicate ip")

    def test_protected_sources(self):
        for src in ("/", "/srv/data", "/srv/data/backups", "/srv/data/backups/rustic", "/etc/pve"):
            self.assertRefused([dict(CT, mounts=[{"src": src, "dst": "/x"}])], "overlaps protected")

    def test_bad_paths_and_network(self):
        self.assertRefused([dict(CT, mounts=[{"src": "/srv/data/../etc", "dst": "/x"}])], "normalised")
        self.assertRefused([dict(CT, mounts=[{"src": "srv", "dst": "/x"}])], "absolute")
        self.assertRefused([dict(CT, ip="192.0.2.21")], "prefix")
        self.assertRefused([dict(CT, hostname="Media_1")], "DNS label")
        self.assertRefused([dict(CT, devices=[{"path": "/srv/x"}])], "under /dev/")
        self.assertRefused([dict(CT, vmid=99)], ">= 100")


class Create(unittest.TestCase):
    def test_argv(self):
        argv = L.lxc_create_argv(ct(), "local")
        self.assertEqual(argv[:4], ["pct", "create", "101",
                                    "local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"])
        joined = " ".join(argv)
        self.assertIn("--rootfs local-lvm:16", joined)
        self.assertIn("--unprivileged 1", joined)
        self.assertIn("--net0 name=eth0,bridge=vmbr0,ip=192.0.2.21/24,gw=192.0.2.1", joined)
        self.assertIn("--mp1 /srv/media,mp=/media,ro=1", joined)
        self.assertIn("--dev0 /dev/dri/renderD128,gid=104", joined)
        self.assertNotIn("tag=", joined)

    def test_vlan_and_dhcp(self):
        opts = L.lxc_options(ct(vlan_tag=30, ip_mode="dhcp"))
        self.assertEqual(opts["net0"], "name=eth0,bridge=vmbr0,ip=dhcp,tag=30")


class Diff(unittest.TestCase):
    def live(self, text=LIVE):
        return L.lxc_parse_config(text)

    def test_second_run_is_noop(self):
        d = L.lxc_diff(ct(), self.live())
        self.assertEqual((d["argv"], d["resize_argv"], d["errors"]), ([], [], []), d)

    def test_unmanaged_keys_ignored(self):
        text = LIVE.replace("type=veth", "type=veth,firewall=1") + "description: hi\ntags: media\n"
        self.assertEqual(L.lxc_diff(ct(), self.live(text))["argv"], [])

    def test_change_keeps_mac(self):
        d = L.lxc_diff(ct(ip="192.0.2.31/24"), self.live())
        net = d["set"]["net0"]
        self.assertIn("ip=192.0.2.31/24", net)
        self.assertIn("hwaddr=BC:24:11:AA:BB:CC", net)
        self.assertEqual(list(d["set"]), ["net0"])

    def test_readonly_flip(self):
        mounts = [CT["mounts"][0], {"src": "/srv/media", "dst": "/media"}]
        d = L.lxc_diff(ct(mounts=mounts), self.live())
        self.assertEqual(d["set"], {"mp1": "/srv/media,mp=/media"})

    def test_removed_bind_mount_and_device_deleted(self):
        d = L.lxc_diff(ct(mounts=CT["mounts"][:1], devices=[]), self.live())
        self.assertEqual(d["delete"], ["dev0", "mp1"])
        self.assertEqual(d["argv"][-2:], ["--delete", "dev0,mp1"])

    def test_storage_volume_mount_left_alone(self):
        text = LIVE + "mp5: local-lvm:vm-101-disk-1,mp=/scratch,size=8G\n"
        d = L.lxc_diff(ct(), self.live(text))
        self.assertEqual(d["delete"], [])
        self.assertTrue(d["warnings"])

    def test_rootfs_grows_never_shrinks(self):
        self.assertEqual(L.lxc_diff(ct(disk=32), self.live())["resize_argv"],
                         ["pct", "resize", "101", "rootfs", "32G"])
        d = L.lxc_diff(ct(disk=8), self.live())
        self.assertEqual(d["resize_argv"], [])
        self.assertTrue(any("shrinking" in w for w in d["warnings"]))

    def test_privileged_live_container_is_an_error(self):
        d = L.lxc_diff(ct(), self.live(LIVE.replace("unprivileged: 1\n", "")))
        self.assertTrue(d["errors"])

    def test_features_order_and_bools(self):
        text = LIVE.replace("features: nesting=1", "features: keyctl=0,nesting=1")
        self.assertEqual(L.lxc_diff(ct(), self.live(text))["argv"], [])
        d = L.lxc_diff(ct(features=["nesting=1", "keyctl=1"]), self.live())
        self.assertIn("keyctl=1", d["set"]["features"])

    def test_pending_section_ignored(self):
        text = LIVE + "\n[snap1]\ncores: 1\n"
        self.assertEqual(L.lxc_diff(ct(), self.live(text))["argv"], [])


class Idmap(unittest.TestCase):
    def test_passthrough_1000(self):
        self.assertEqual(L.lxc_idmap([1000]), [
            "lxc.idmap: u 0 100000 1000", "lxc.idmap: u 1000 1000 1",
            "lxc.idmap: u 1001 101001 64535",
            "lxc.idmap: g 0 100000 1000", "lxc.idmap: g 1000 1000 1",
            "lxc.idmap: g 1001 101001 64535"])

    def test_ranges_cover_65536_ids(self):
        lines = [ln.split() for ln in L.lxc_idmap([1000, 1001, 33]) if " u " in ln]
        self.assertEqual(sum(int(x[-1]) for x in lines), 65536)
        self.assertEqual(L.lxc_idmap([]), [])

    def test_conf_rewrite_keeps_snapshots(self):
        raw = "arch: amd64\nlxc.idmap: u 0 100000 65536\nhostname: x\n\n[snap]\nlxc.idmap: old\n"
        out = L.lxc_conf_set_idmap(raw, ["lxc.idmap: new"])
        self.assertEqual(out, "arch: amd64\nhostname: x\nlxc.idmap: new\n\n[snap]\nlxc.idmap: old\n")
        self.assertEqual(L.lxc_conf_set_idmap(out, ["lxc.idmap: new"]), out)

    def test_validate(self):
        errors = L.lxc_validate([dict(CT, idmap=[0])], DEFAULTS, FORBIDDEN)
        self.assertTrue(any("idmap" in e for e in errors))
        self.assertEqual(L.lxc_validate([dict(CT, idmap=[1000])], DEFAULTS, FORBIDDEN), [])


class HostPath(unittest.TestCase):
    MOUNTS = [{"src": "/srv/data/appdata/attic", "dst": "/opt/attic/data"},
              {"src": "/srv/data/files", "dst": "/mnt/drives/files"},
              {"src": "/srv/data", "dst": "/mnt"}]

    def test_longest_match(self):
        self.assertEqual(L.lxc_host_path("/mnt/drives/files/x", self.MOUNTS), "/srv/data/files/x")
        self.assertEqual(L.lxc_host_path("/mnt/drives/files", self.MOUNTS), "/srv/data/files")
        self.assertEqual(L.lxc_host_path("/mnt/other", self.MOUNTS), "/srv/data/other")
        self.assertIsNone(L.lxc_host_path("/opt/x", self.MOUNTS))
        self.assertIsNone(L.lxc_host_path("/mnt-x", self.MOUNTS[:2]))


if __name__ == "__main__":
    unittest.main()
