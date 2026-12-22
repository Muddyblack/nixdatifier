import QtQuick
import QtTest
import "../package/contents/ui" as App
import "../package/contents/ui/shared" as UI

Item {
    width: 600
    height: 740
    App.Settings {
        id: cfg
        showNotifications: false
        showPackageIcons: false
    }
    Component {
        id: executor
        QtObject {
            function exec(cmd, cb) {
                jobs.push({
                    cmd: cmd,
                    callback: cb
                });
            }
        }
    }
    property var jobs: []
    App.Engine {
        id: core
        settings: cfg
        executor: executor
        autoStart: false
    }
    App.UpdatesTab {
        id: updates
        width: 550
        height: 550
        activeViewMode: "updates"
        accentColor: "#91bcff"
        textColor: "white"
        fs: 1
        isCheckingFlake: false
        lastFlakeCheckTime: ""
        iconStyle: "colored"
        flakeUpdates: core.flakeUpdates
        dryRunCache: core.dryRunCache
        isDryRunning: core.isDryRunning
        onDryRunRequested: (name, ref) => core.runDryPreview(name, ref)
    }
    TestCase {
        name: "SharedEngine"
        when: windowShown
        function init() {
            resetHosts();
            core.isNixOS = true;
            core.systemDetected = true;
            jobs = [];
            core.isCheckingFlake = false;
            core._probeRaw = "";
            core.autoStart = false;
            core._diskProbeRunning = false;
            core._diskFreeProbeRunning = false;
            core._diskProbeDirty = false;
            core._lastDiskProbeMs = 0;
            core._lastDiskRequestMs = 0;
            core.diskUsageError = "";
            core._impSizesDirty = false;
            core.isMeasuringImpermanence = false;
            core.isBusy = false;
            core.isLoadingHistory = false;
            core.isLoadingGens = false;
            core.isLoadingSecrets = false;
            core.isProbingImpermanence = false;
            core.isListingImpermanence = false;
            core.isScanningImpermanence = false;
            core.isAnalyzingImpermanence = false;
            core.isRemovingImpermanence = false;
            core.impermanenceRemovalStates = ({});
            core.activeJobs = 0;
            core.isLoadingPairDiff = false;
            core.isLoadingDetails = false;
            core.isDryRunning = false;
            core.previewingAhead = false;
            core.dryRunCache = {};
            core.flakeUpdates = [];
            core.detailsCache = {};
            core.configDiffCache = {};
            core.storePathCache = {};
            core.shellPackages = {};
            core.pendingIcons = {};
            core.pendingMeta = {};
            core.expanded = false;
            core.selectedGenNum = -1;
            core.queuedDetails = -1;
            core.countingChanges = false;
            core.countsQueue = [];
            core.generationCounts = {};
            core.pairDiffCache = {};
            core.toasts = [];
            core.flakeEpoch = 0;
            core.resolvedFlakePath = "/tmp/test flake's dir";
            core.lockFingerprint = "lock-a";
            core.iconCache = {};
            core.metaCache = {};
            updates.openPreviews = {};
            core.generations = [
                {
                    number: 661,
                    active: true,
                    booted: false
                },
                {
                    number: 660,
                    active: false,
                    booted: true
                }
            ];
            core.activeGenNum = 661;
            core.bootedGenNum = 660;
        }
        function test_probe_settings_separate_cache_and_discard_pending_results() {
            const originalTarballs = cfg.checkTarballs;
            const originalDeep = cfg.deepInputCheck;
            const originalName = core.flakeCacheName;
            core.isCheckingFlake = false;
            core.checkFlakeUpdates();
            compare(jobs.length, 1);
            const pending = jobs[0];
            cfg.checkTarballs = !originalTarballs;
            verify(core.flakeCacheName !== originalName);
            core._lastFlakeCacheTs = 123;
            cfg.deepInputCheck = !originalDeep;
            compare(core._lastFlakeCacheTs, 0);
            pending.callback(pending.cmd, "nixpkgs\tok\told\tnew\t1\thttps://example.org\tgithub:o/r/new", "", 0);
            compare(core.flakeUpdates.length, 0);
            compare(jobs.length, 1); // stale results must not be written to the new cache
            cfg.checkTarballs = originalTarballs;
            cfg.deepInputCheck = originalDeep;
            compare(core.flakeCacheName, originalName);
        }
        function test_probe_settings_discard_pending_cache_read() {
            const original = cfg.deepInputCheck;
            let timestamp = -1;
            core.readFlakeCache(function (ts, tsv) {
                timestamp = ts;
            });
            const pending = jobs[0];
            cfg.deepInputCheck = !original;
            pending.callback(pending.cmd, "123\nnixpkgs\tok\told\tnew", "", 0);
            compare(timestamp, 0);
            cfg.deepInputCheck = original;
        }
        function test_shared_settings_are_pulled_before_start_and_pushed_after_changes() {
            core.syncSettings = true;
            core._syncReady = false;
            core.start();
            compare(jobs.length, 1);
            verify(jobs[0].cmd.indexOf("config sync pull") >= 0);
            jobs[0].callback(jobs[0].cmd, JSON.stringify({
                flakePath: "/from/terminal",
                checkInterval: 21600
            }), "", 0);
            compare(cfg.flakePath, "/from/terminal");
            compare(cfg.checkInterval, 21600);
            verify(core._syncReady);
            // What came from the file is not written straight back.
            wait(800);
            for (const job of jobs)
                verify(job.cmd.indexOf("config sync push") < 0);
            cfg.flakePath = "/from/window";
            tryVerify(() => jobs.some(job => job.cmd.indexOf("config sync push") >= 0));
            core.syncSettings = false;
            cfg.flakePath = "";
        }
        function test_unusable_command_line_keeps_the_windows_own_settings() {
            core.syncSettings = true;
            core._syncReady = false;
            core.start();
            jobs[0].callback(jobs[0].cmd, "", "boom", 127);
            verify(!core.syncSettings);
            verify(jobs.length > 1);
        }
        function test_profile_tool_lists_and_changes_packages_through_the_cli() {
            core.loadProfile();
            compare(jobs.length, 1);
            verify(jobs[0].cmd.indexOf("--json profile") >= 0);
            jobs[0].callback(jobs[0].cmd, JSON.stringify([
                {
                    name: "hello",
                    package: "hello-2.12.3",
                    source: "flake:nixpkgs"
                }
            ]), "", 0);
            compare(core.profilePackages.length, 1);
            compare(core.profilePackages[0].name, "hello");
            verify(!core.isLoadingProfile);

            jobs = [];
            core.runProfileAction("install", "nixpkgs#it's");
            compare(jobs.length, 1);
            verify(jobs[0].cmd.indexOf("--yes") >= 0);
            verify(jobs[0].cmd.indexOf("profile install 'nixpkgs#it'\\''s'") >= 0);
            verify(core.isBusy);
            core.runProfileAction("remove", "hello");
            compare(jobs.length, 1, "a second change waits for the first");
            jobs[0].callback(jobs[0].cmd, "", "", 0);
            verify(!core.isBusy);
            // The list is read again once the change is done.
            verify(jobs.some(job => job.cmd.indexOf("--json profile") >= 0));
            core.activeViewMode = "tools";
        }
        function useHosts() {
            core.hosts = [
                {
                    name: "laptop",
                    target: "",
                    local: true,
                    source: "local"
                },
                {
                    name: "server",
                    target: "me@server.lan",
                    local: false,
                    source: "config"
                },
                {
                    name: "nas",
                    target: "",
                    local: false,
                    source: "flake"
                }
            ];
        }
        function resetHosts() {
            core.currentHost = "";
            core.hosts = [];
            core.hostStatus = ({});
            core.hostGenerationCache = ({});
            core.hostError = "";
            core.hostStaleSince = 0;
        }
        function test_hosts_stay_hidden_until_there_is_another_machine() {
            compare(core.hasHosts, false);
            core.hosts = [
                {
                    name: "laptop",
                    target: "",
                    local: true,
                    source: "local"
                },
                {
                    name: "nas",
                    target: "",
                    local: false,
                    source: "flake"
                }
            ];
            compare(core.hasHosts, false); // a host with no ssh target cannot be looked at
            useHosts();
            compare(core.hasHosts, true);
            resetHosts();
        }
        function test_hosts_are_listed_from_the_helper() {
            core.settings.hostTargets = "server=me@server.lan";
            core.refreshHosts();
            const job = jobs[jobs.length - 1];
            verify(job.cmd.indexOf("/hosts' list " + core.shq(core.flakePath) + " 'server=me@server.lan'") >= 0);
            job.callback(job.cmd, "laptop\t\t1\tlocal\nnas\t\t0\tflake\nserver\tme@server.lan\t0\tconfig\n", "", 0);
            compare(core.hosts.length, 3);
            compare(core.localHostName, "laptop");
            compare(core.hasHosts, true);
            core.settings.hostTargets = "";
            resetHosts();
        }
        function test_choosing_a_host_runs_the_read_helpers_over_ssh() {
            useHosts();
            core.generations = [
                {
                    number: 5,
                    active: true,
                    booted: true
                }
            ];
            core.selectHost("nas"); // no ssh target: refused
            compare(core.currentHost, "");
            core.selectHost("server");
            compare(core.currentHost, "server");
            compare(core.isRemote, true);
            compare(core.generations.length, 0); // nothing of the other machine is kept
            const job = jobs[jobs.length - 1];
            compare(job.cmd, "'" + core.scriptDir + "remote' 'me@server.lan' 'generations'");
            core.isLoadingGens = false;
            jobs = [];
            core.probeHealth(true);
            verify(jobs[0].cmd.indexOf("cached 'hosthealth:server' 0 -- '" + core.scriptDir + "remote' 'me@server.lan' 'health'") >= 0);
            core.isProbingHealth = false;
            jobs = [];
            core.probeFreeDiskSpace();
            verify(jobs[0].cmd.indexOf("/remote' 'me@server.lan' 'diskusage' --free") >= 0);
            core._diskFreeProbeRunning = false;
            resetHosts();
            compare(core.helper("health"), "'" + core.scriptDir + "health'");
        }
        function test_changes_on_a_host_pass_its_name_to_the_cli() {
            useHosts();
            core.currentHost = "server";
            core.generations = [
                {
                    number: 3,
                    active: false,
                    booted: false
                }
            ];
            core.executeAction(3, "switch");
            verify(jobs[jobs.length - 1].cmd.indexOf(" --host 'server' switch 3") >= 0);
            core.isBusy = false;
            jobs = [];
            core.executeCleanup("gc");
            verify(jobs[0].cmd.indexOf(" --host 'server' gc") >= 0);
            core.isBusy = false;
            jobs = [];
            core.executeCleanup("optimise"); // this machine only
            compare(jobs.length, 0);
            core.toasts = [];
            core.currentHost = "";
            core.generations = [
                {
                    number: 3,
                    active: false,
                    booted: false
                }
            ];
            core.executeAction(3, "switch");
            verify(jobs[jobs.length - 1].cmd.indexOf("--host") < 0);
            core.isBusy = false;
            resetHosts();
        }
        function test_an_unreachable_host_keeps_its_last_answer_greyed() {
            useHosts();
            core.currentHost = "server";
            const text = "/nix/store/aaa-system\n/nix/store/aaa-system\n2026-11-01 10:00:00.0 +0100 '/nix/var/nix/profiles/system-5-link' -> '/nix/store/aaa-system'\n";
            core.applyRemoteGenerations(text, 0, "");
            compare(core.generations.length, 1);
            compare(core.hostError, "");
            core.applyRemoteGenerations("", 255, "ssh: connect to host server.lan port 22: Connection timed out");
            compare(core.generations.length, 1);
            verify(core.hostError.indexOf("timed out") >= 0);
            verify(core.hostStaleSince > 0);
            core.applyRemoteGenerations(text, 0, "");
            compare(core.hostStaleSince, 0);
            resetHosts();
            core.generations = [];
        }
        function test_the_recorded_config_commits_belong_to_this_machine_only() {
            useHosts();
            core.currentHost = "server";
            core.generations = [
                {
                    number: 3,
                    active: false,
                    booted: false
                }
            ];
            jobs = [];
            core.loadConfigDiff(3);
            compare(jobs.length, 0);
            compare(core.configDiffCache[3].status, "unavailable");
            core.snapshotActiveConfig();
            compare(jobs.length, 0);
            resetHosts();
        }
        function test_non_nixos_startup_and_guards() {
            core.isNixOS = false;
            core.systemDetected = false;
            core.activeViewMode = "tools";
            core.start();
            compare(jobs.length, 3); // sysinfo, history and the persistent-folder check
            verify(jobs[0].cmd.indexOf("/sysinfo'") >= 0);
            jobs[0].callback(jobs[0].cmd, "ubuntu--- ---1h--- --- ---0", "", 0);
            compare(core.isNixOS, false);
            compare(core.systemDetected, true);
            compare(core.activeViewMode, "tools");
            compare(jobs.length, 3);
            core.refreshGenerations();
            core.probeSecrets();
            core.refreshFlakeContext();
            core.checkFlakeUpdates();
            core.executeAction(661, "delete");
            core.executeCleanup("gc-all");
            core.runDryPreview("nixpkgs", "");
            core.runCustomCommand("nixos-rebuild switch", "Rebuild");
            compare(jobs.length, 3);
            core.activeViewMode = "health";
            core.parseSysInfo("ubuntu--- ---2h--- --- ---0");
            compare(core.activeViewMode, "health");
        }
        function test_config_repo_status_and_push() {
            cfg.configRepoPath = "/home/u/my config";
            core.probeGitStatus();
            compare(jobs.length, 1);
            verify(jobs[0].cmd.indexOf("/git-push' status '/home/u/my config'") >= 0, jobs[0].cmd);
            jobs[0].callback(jobs[0].cmd, "repo=/home/u/my config\nbranch=main\nupstream=origin/main\nahead=2\nbehind=0\n\x1e\n M flake.lock\n?? modules/x.nix\n", "", 0);
            compare(core.gitStatus.branch, "main");
            compare(core.gitStatus.ahead, 2);
            compare(core.gitStatus.clean, false);
            compare(core.gitStatus.files.map(f => f.status + "|" + f.path), [" M|flake.lock", "??|modules/x.nix"]);
            jobs = [];
            core.pushConfigRepo("-fix: it's done");
            verify(core.isBusy);
            verify(core.isPushing);
            compare(jobs.length, 1);
            compare(jobs[0].cmd.indexOf("NIXDATIFIER_CONFIG_REPO='/home/u/my config' "), 0, jobs[0].cmd);
            verify(jobs[0].cmd.indexOf(" push --message '-fix: it'\\''s done'") >= 0, jobs[0].cmd);
            jobs[0].callback(jobs[0].cmd, "→ git push\n ! [rejected]  main -> main (fetch first)\n→ why: The remote moved.\n→ fix: git pull --rebase", "", 1);
            verify(!core.isBusy);
            verify(!core.isPushing);
            compare(core.pushResult.ok, false);
            compare(core.pushResult.output, "→ git push\n ! [rejected]  main -> main (fetch first)");
            compare(core.pushResult.why, "The remote moved.");
            compare(core.pushResult.fix, "git pull --rebase");
            verify(jobs.some(j => j.cmd.indexOf("/git-push' fetch") >= 0), "a refused push asks the remote what is new");
            jobs[jobs.findIndex(j => j.cmd.indexOf("/git-push' fetch") >= 0)].callback("", "", "git-push: /home/u/my config is not a git repository", 3);
            compare(core.gitStatus.isError, true);
            cfg.configRepoPath = "";
            core.gitStatus = null;
            core.pushResult = null;
        }
        function test_nixos_startup_waits_for_detection() {
            core.isNixOS = false;
            core.systemDetected = false;
            core.start();
            compare(jobs.length, 3);
            jobs[0].callback(jobs[0].cmd, "host---26.05---1h---today--- ---1", "", 0);
            compare(core.isNixOS, true);
            compare(core.activeViewMode, cfg.defaultView || "timeline");
            verify(jobs.some(j => j.cmd.indexOf("/generations'") >= 0));
            verify(jobs.some(j => j.cmd.indexOf("/secrets'") >= 0));
            verify(jobs.some(j => j.cmd.indexOf("/flake-context'") >= 0));
            core.isLoadingGens = false;
            core.isLoadingSecrets = false;
        }
        function test_failed_detection_keeps_system_actions_disabled() {
            core.isNixOS = false;
            core.systemDetected = false;
            core.start();
            jobs[0].callback(jobs[0].cmd, "", "failed", 1);
            compare(core.isNixOS, false);
            compare(core.systemDetected, false);
            compare(jobs.length, 3);
            verify(core.toasts.length > 0);
        }
        function fixtureInput() {
            return {
                input: "nixpkgs",
                oldRev: "abc",
                newRev: "def",
                revisionKey: "abc\ndef",
                overrideRef: "github:NixOS/nixpkgs/def",
                url: "https://github.com/NixOS/nixpkgs"
            };
        }
        function test_package_lookups_share_pending_work_and_retry_errors() {
            cfg.showPackageIcons = true;
            const packages = [
                {
                    name: "test-package"
                },
                {
                    name: "test-package"
                }
            ];
            core.loadIcons(packages);
            core.loadIcons(packages);
            core.loadMeta(packages);
            core.loadMeta(packages);
            compare(jobs.length, 2);
            jobs[0].callback(jobs[0].cmd, "", "failed", 1);
            jobs[1].callback(jobs[1].cmd, "", "failed", 1);
            core.loadIcons(packages);
            core.loadMeta(packages);
            compare(jobs.length, 4);
            jobs[2].callback(jobs[2].cmd, "test-package\tapp-icon", "", 0);
            jobs[3].callback(jobs[3].cmd, "test-package\thttps://example.org\tnixpkgs", "", 0);
            core.loadIcons(packages);
            core.loadMeta(packages);
            compare(jobs.length, 4);
            compare(core.iconCache["test-package"], "app-icon");
            compare(core.metaCache["test-package"].url, "https://example.org");
            compare(Object.keys(core.pendingIcons).length, 0);
            compare(Object.keys(core.pendingMeta).length, 0);
            cfg.showPackageIcons = false;
        }
        function test_flake_failure_notice_includes_reason() {
            core.parseFlakeProbe("nixpkgs\tunreachable\told\t\t0\turl\t\tDNS lookup failed", true, true);
            compare(core.toasts.length, 1);
            verify(core.toasts[0].msg.includes("nixpkgs (DNS lookup failed)"));
        }
        function test_generation_counts_deduplicate_and_reject_stale_results() {
            core.activeViewMode = "timeline";
            core.generations = [
                {
                    number: 661,
                    storePath: "/nix/store/new"
                },
                {
                    number: 660,
                    storePath: "/nix/store/old"
                }
            ];
            core.requestGenerationCounts(661);
            core.requestGenerationCounts(661);
            compare(core.countsQueue.length, 1);
            core.loadNextGenerationCounts();
            compare(jobs.length, 0, "Counts wait while the popup is closed");
            core.expanded = true;
            core.isBusy = true;
            core.loadNextGenerationCounts();
            compare(jobs.length, 0, "User mutations take priority");
            core.isBusy = false;
            core.loadNextGenerationCounts();
            compare(jobs.length, 1);
            verify(core.countingChanges);
            core.loadNextGenerationCounts();
            compare(jobs.length, 1);
            const oldJob = jobs[0];
            core.generations = [
                {
                    number: 661,
                    storePath: "/nix/store/replaced"
                },
                core.generations[1]];
            core.requestGenerationCounts(661);
            oldJob.callback(oldJob.cmd, '{"added":99,"removed":0,"changed":0}', "", 0);
            compare(core.generationCounts[661].status, "loading");
            core.loadNextGenerationCounts();
            const newJob = jobs[1];
            newJob.callback(newJob.cmd, '{"added":2,"removed":4,"changed":3}', "", 0);
            compare(core.generationCounts[661].added, 2);
            compare(core.generationCounts[661].removed, 4);
            compare(core.generationCounts[661].changed, 3);
            core.requestGenerationCounts(661);
            compare(core.countsQueue.length, 0);
            compare(core.activeJobs, 0);
            core.expanded = false;
        }
        function test_generation_count_errors_stay_unknown_and_pause_retries() {
            core.activeViewMode = "timeline";
            core.generations = [
                {
                    number: 661,
                    storePath: "/nix/store/new",
                    previousNumber: 660,
                    previousStorePath: "/nix/store/old"
                }
            ];
            compare(core.countPair(661).baseNum, 660, "The last displayed generation keeps its earlier baseline");
            compare(core.getPreviousGen(661), 660, "Expanded details use the same baseline as the header counts");
            core.expanded = true;
            core.requestGenerationCounts(661);
            core.loadNextGenerationCounts();
            const job = jobs[0];
            job.callback(job.cmd, '{"added":-1,"removed":0,"changed":0}', "", 0);
            compare(core.generationCounts[661].status, "error");
            verify(core.generationCounts[661].added === undefined);
            core.requestGenerationCounts(661);
            compare(core.countsQueue.length, 0);
            compare(core.toasts.length, 0);
            core.expanded = false;
        }
        function test_pair_diff_first_record_and_direction() {
            core.parsePairDiff(661, 660, "26.05\x1ekernel\x1eone: ∅ → 1.0, +2 KiB\ntwo: 2.0 → ∅, -3 MiB\nthree: 1.0 → 2.0, +1 MiB\x1e123");
            const diff = core.pairDiffCache["661_660"].diff;
            compare(diff.length, 3);
            compare(diff[0].name, "one");
            compare(diff[0].type, "added");
            compare(diff[1].type, "removed");
            compare(diff[2].type, "upgrade");
            compare(diff[1].storeProfile, "/nix/var/nix/profiles/system-660-link");
        }
        function test_generation_caches_release_removed_history_and_late_results() {
            core.detailsCache = {
                661: {
                    partial: false
                },
                660: {
                    partial: false
                }
            };
            core.configDiffCache = {
                660: {
                    diff: "old configuration"
                }
            };
            core.generationCounts = {
                660: {
                    status: "ok"
                }
            };
            core.countsQueue = [
                {
                    number: 660
                }
            ];
            core.pairDiffCache = {
                "661_660": {
                    diff: []
                }
            };
            core.loadGenSummaries();
            core.loadConfigDiff(661);
            core.detailsCache = {};
            core.loadGenDetails(660);
            core.pairDiffCache = {};
            core.comparePair(661, 660);
            const pending = jobs.slice();
            core.generations = [];
            pending.forEach(job => job.callback(job.cmd, "661\x1e26.05\x1ekernel\x1d660\x1e26.05\x1ekernel", "", 0));
            compare(Object.keys(core.detailsCache).length, 0);
            compare(Object.keys(core.configDiffCache).length, 0);
            compare(Object.keys(core.generationCounts).length, 0);
            compare(Object.keys(core.pairDiffCache).length, 0);
            compare(core.countsQueue.length, 0);
            verify(!core.isLoadingDetails);
            verify(!core.isLoadingConfigDiff);
            verify(!core.isLoadingPairDiff);
        }
        function test_summaries_retain_only_displayed_generations() {
            core.loadGenSummaries();
            const records = [];
            for (let n = 1; n <= 1000; ++n)
                records.push(n + "\x1e26.05\x1e/nix/store/kernel/linux-6.12/bzImage");
            jobs[0].callback(jobs[0].cmd, records.join("\x1d"), "", 0);
            compare(Object.keys(core.detailsCache).length, 2);
            verify(core.detailsCache[661].partial);
            verify(core.detailsCache[660].partial);
        }
        function test_pair_comparisons_have_a_fixed_retention_limit() {
            for (let n = 1; n <= 100; ++n)
                core.parsePairDiff(n + 1, n, "26.05\x1ekernel\x1e");
            compare(Object.keys(core.pairDiffCache).length, 24);
            verify(core.pairDiffCache["101_100"] !== undefined);
            verify(core.pairDiffCache["2_1"] === undefined);
        }
        function test_package_and_project_caches_are_bounded() {
            cfg.showPackageIcons = true;
            const packages = [], icons = [], meta = [];
            for (let n = 0; n < 4200; ++n) {
                packages.push({
                    name: "pkg-" + n
                });
                icons.push("pkg-" + n + "\tapp-icon");
                meta.push("pkg-" + n + "\thttps://example.org\tnixpkgs");
            }
            core.loadIcons(packages);
            core.loadMeta(packages);
            jobs[0].callback(jobs[0].cmd, icons.join("\n"), "", 0);
            jobs[1].callback(jobs[1].cmd, meta.join("\n"), "", 0);
            compare(Object.keys(core.iconCache).length, 4096);
            compare(Object.keys(core.metaCache).length, 4096);
            compare(core.iconCache["pkg-4199"], "app-icon");
            compare(core.metaCache["pkg-4199"].source, "nixpkgs");
            cfg.showPackageIcons = false;
            for (let n = 0; n < 300; ++n) {
                core.resolveStorePath({
                    name: "pkg-" + n,
                    storeProfile: "/profile",
                    newVersion: "1"
                });
                const job = jobs[jobs.length - 1];
                job.callback(job.cmd, "/nix/store/pkg-" + n, "", 0);
            }
            compare(Object.keys(core.storePathCache).length, 256);
            compare(core.storePathCache["/profile|pkg-299|1"].path, "/nix/store/pkg-299");
            for (let n = 0; n < 50; ++n) {
                core.loadShellPackages("/project-" + n, "default");
                const job = jobs[jobs.length - 1];
                job.callback(job.cmd, "hello\n", "", 0);
            }
            compare(Object.keys(core.shellPackages).length, 32);
            compare(core.shellPackages["/project-49#default"].names[0], "hello");
        }
        function test_summary_cache_still_loads_details() {
            core.detailsCache = {
                661: {
                    partial: true,
                    nixosVer: "26.05"
                }
            };
            core.loadGenDetails(661);
            verify(jobs.some(job => job.cmd.indexOf("/details'") >= 0));
            verify(core.isLoadingDetails);
        }
        function test_click_during_a_load_is_answered_next() {
            const detailJobs = () => jobs.filter(job => job.cmd.indexOf("/details'") >= 0);
            core.loadGenDetails(661);
            core.loadGenDetails(660);
            compare(core.selectedGenNum, 660, "Opens at once");
            compare(detailJobs().length, 1);
            detailJobs()[0].callback("", "26.05\x1ekernel\x1efoo: 1 → 2, +1.0 KiB\x1e1000", "", 0);
            compare(detailJobs().length, 2);
            verify(detailJobs()[1].cmd.indexOf("system-660-link") >= 0);
            verify(core.isLoadingDetails);
            detailJobs()[1].callback("", "26.05\x1ekernel\x1e\x1e1000", "", 0);
            verify(!core.isLoadingDetails);
            verify(core.hasDetails(661) && core.hasDetails(660));
            core.loadGenDetails(661);
            compare(detailJobs().length, 2, "Known: shown without a process");
        }
        function test_a_collapsed_generation_is_not_loaded_later() {
            core.loadGenDetails(661);
            core.loadGenDetails(660);
            core.selectedGenNum = -1;
            jobs.find(job => job.cmd.indexOf("/details'") >= 0).callback("", "", "failed", 1);
            compare(jobs.filter(job => job.cmd.indexOf("/details'") >= 0).length, 1);
            compare(core.queuedDetails, -1);
        }
        function test_details_are_cached_by_store_path_and_read_ahead_quietly() {
            core.generations = [
                {
                    number: 661,
                    storePath: "/nix/store/new"
                },
                {
                    number: 660,
                    storePath: "/nix/store/old"
                }
            ];
            jobs = [];
            const work = core.activeJobs;
            core.prefetchDetails();
            compare(jobs.length, 1);
            verify(jobs[0].cmd.indexOf("cached 'details:/nix/store/new|/nix/store/old'") > 0);
            compare(core.activeJobs, work, "Reading ahead is not shown as work");
            verify(!core.isLoadingDetails);
            compare(core.selectedGenNum, -1);
            jobs[0].callback("", "26.05\x1ekernel\x1efoo: 1 → 2, +1.0 KiB\x1e1000", "", 0);
            verify(core.hasDetails(661));
            compare(jobs.length, 1, "Icons and homepages wait until it is opened");
            core.prefetchDetails();
            compare(jobs.length, 2);
            jobs[1].callback("", "", "failed", 1);
            compare(core.toasts.length, 0);
            compare(core.nextPrefetch(), -1, "A failure is not retried in a loop");
            core.prefetchTried = {};
        }
        function test_preview_ahead_is_silent_until_asked_for() {
            const second = Object.assign(fixtureInput(), {
                input: "other",
                overrideRef: "github:o/other/def"
            });
            core.previewTried = {};
            core.flakeUpdates = [fixtureInput(), second];
            core.previewAhead();
            compare(jobs.length, 1);
            verify(jobs[0].cmd.indexOf("/run' ahead -- ") > 0);
            jobs[0].callback("", "", "", 75);
            compare(core.dryRunCache.nixpkgs, undefined, "Declined: nothing to show");
            compare(core.nextPreviewAhead().input, "other", "and not tried again");
            core.previewAhead();
            compare(jobs.length, 2);
            updates.togglePreview(second);
            compare(jobs.length, 2, "Joins the run that is under way");
            jobs[1].callback("", "", "", 75);
            compare(jobs.length, 3, "Asked for: it runs regardless");
            verify(jobs[2].cmd.indexOf("ahead") < 0);
            jobs[2].callback("", "SUMMARY\t1\t1\t0\t1\nfetch\tapp\t1\t2", "", 0);
            compare(core.dryRunCache.other.status, "ok");
            compare(core.nextPreviewAhead(), null);
            core.previewTried = {};
        }
        function test_a_click_never_waits_behind_a_preview_ahead() {
            const second = Object.assign(fixtureInput(), {
                input: "other",
                overrideRef: "github:o/other/def"
            });
            core.previewTried = {};
            core.flakeUpdates = [fixtureInput(), second];
            const work = core.activeJobs;
            core.previewAhead();
            verify(!core.isDryRunning);
            compare(core.activeJobs, work, "Not shown as work");
            updates.togglePreview(second);
            compare(jobs.length, 2, "Starts at once");
            verify(!core.dryRunCache.other.queued);
            jobs[0].callback("", "OK: already up to date", "", 0);
            verify(core.isDryRunning, "The clicked one is still running");
            jobs[1].callback("", "OK: already up to date", "", 0);
            verify(!core.isDryRunning);
            compare(core.dryRunCache.other.status, "ok");
            core.previewTried = {};
        }
        function test_preview_ahead_looks_up_extras_only_when_opened() {
            core.previewTried = {};
            const input = fixtureInput();
            core.flakeUpdates = [input];
            core.previewAhead();
            jobs[0].callback("", "SUMMARY\t1\t1\t0\t1\nfetch\tapp\t1\t2", "", 0);
            compare(core.dryRunCache.nixpkgs.packages.length, 1);
            compare(jobs.length, 1);
            updates.togglePreview(input);
            verify(jobs.length > 1, "Homepages are looked up once it is open");
            verify(!jobs.slice(1).some(j => j.cmd.indexOf("dry-run-preview") >= 0));
            core.previewTried = {};
        }
        function test_previews_wait_for_each_other() {
            const second = Object.assign(fixtureInput(), {
                input: "other",
                overrideRef: "github:o/other/def"
            });
            core.flakeUpdates = [fixtureInput(), second];
            updates.togglePreview(core.flakeUpdates[0]);
            updates.togglePreview(core.flakeUpdates[1]);
            verify(updates.openPreviews.other, "A click always opens the card");
            compare(jobs.length, 1);
            verify(core.dryRunCache.other.queued);
            jobs[0].callback("", "OK: already up to date", "", 0);
            tryCompare(jobs, "length", 2);
            verify(!core.dryRunCache.other.queued);
            jobs[1].callback("", "OK: already up to date", "", 0);
            compare(core.dryRunCache.other.status, "ok");
            wait(0);
            compare(jobs.length, 2);
        }
        function test_collapse_preserves_preview_and_does_not_relaunch() {
            const input = fixtureInput();
            core.flakeUpdates = [input];
            core.dryRunCache = {
                nixpkgs: {
                    status: "ok",
                    packages: []
                }
            };
            updates.togglePreview(input);
            verify(updates.openPreviews.nixpkgs);
            core.isDryRunning = true;
            updates.togglePreview(input);
            verify(!updates.openPreviews.nixpkgs);
            verify(core.dryRunCache.nixpkgs.status === "ok");
            updates.togglePreview(input);
            verify(updates.openPreviews.nixpkgs);
            compare(jobs.length, 0);
        }
        function test_preview_timeout_clears_busy_state_and_allows_retry() {
            const input = fixtureInput();
            core.flakeUpdates = [input];
            core.runDryPreview(input.input, input.overrideRef);
            compare(jobs.length, 1);
            verify(jobs[0].cmd.startsWith("timeout --kill-after=5s 180s "));
            jobs[0].callback(jobs[0].cmd, "", "", 124);
            verify(!core.isDryRunning);
            verify(!core.isSpinning);
            compare(core.dryRunCache[input.input].status, "error");
            verify(core.dryRunCache[input.input].errorMsg.includes("timed out"));
            core.runDryPreview(input.input, input.overrideRef);
            compare(jobs.length, 2);
            jobs[1].callback(jobs[1].cmd, "OK: already up to date", "", 0);
            compare(core.dryRunCache[input.input].status, "ok");
        }

        function test_preview_summary_is_parsed_and_shown() {
            const input = fixtureInput();
            core.flakeUpdates = [input];
            core.runDryPreview(input.input, input.overrideRef);
            compare(jobs.length, 1);
            jobs[0].callback(jobs[0].cmd, "SUMMARY\t1073741824\t3221225472\t38\t120\nbuild\tfoo\t1.0\t1.2\nfetch\tapp\t1\t2", "", 0);
            const entry = core.dryRunCache[input.input];
            compare(entry.status, "ok");
            compare(entry.packages.length, 2);
            compare(entry.packages[0].action, "build");
            compare(entry.summary.downloadBytes, 1073741824);
            compare(entry.summary.unpackedBytes, 3221225472);
            compare(entry.summary.toBuild, 38);
            compare(entry.summary.toFetch, 120);
            verify(updates.costText(entry.summary).indexOf("38 to build") >= 0);
            verify(updates.costText(entry.summary).indexOf("1") >= 0);
            updates.previewWarnMiB = 512;
            verify(updates.overWarnSize(entry.summary));
            updates.previewWarnMiB = 0;
            verify(!updates.overWarnSize(entry.summary));
            updates.previewWarnMiB = 2048;
            verify(!updates.overWarnSize(entry.summary));
        }
        function test_preview_without_summary_still_loads() {
            const input = fixtureInput();
            core.flakeUpdates = [input];
            core.runDryPreview(input.input, input.overrideRef);
            jobs[0].callback(jobs[0].cmd, "SUMMARY\t\t\t0\t3\nfetch\tapp\t1\t2", "", 0);
            const entry = core.dryRunCache[input.input];
            compare(entry.packages.length, 1);
            compare(entry.summary.downloadBytes, -1);
            verify(updates.costText(entry.summary).indexOf("3") >= 0);
            verify(!updates.overWarnSize(entry.summary));
        }

        function cveScanJson(stale) {
            return JSON.stringify({
                storePath: "/nix/store/x-nixos-system",
                scannedAt: 1700000000,
                stale: stale,
                scanner: "vulnix 1.12.4",
                whitelist: "",
                counts: {
                    critical: 1,
                    high: 0,
                    medium: 1,
                    low: 0,
                    unknown: 0
                },
                cves: 2,
                whitelisted: 0,
                affectedPackages: 2,
                packages: [
                    {
                        name: "openssl-3.6.5",
                        pname: "openssl",
                        version: "3.6.5",
                        severity: "critical",
                        cves: [
                            {
                                id: "CVE-2026-1",
                                score: 9.8,
                                severity: "critical",
                                url: "https://nvd.nist.gov/vuln/detail/CVE-2026-1",
                                whitelisted: false
                            }
                        ]
                    }
                ]
            });
        }
        function test_cve_hidden_without_scanner_and_scans_only_once_opted_in() {
            core.resetCve();
            core.isScanningCve = false;
            core.refreshCve();
            compare(jobs.length, 1);
            verify(jobs[0].cmd.endsWith("/cve' status"));
            verify(jobs[0].cmd.indexOf("NIXDATIFIER_CVE_NIX_RUN") < 0);
            jobs[0].callback(jobs[0].cmd, "scanner=\nwhitelist=\nwhitelist_error=\nscanned=0\n", "", 0);
            verify(!core.cveAvailable);
            compare(jobs.length, 1); // no scanner: nothing else runs
            compare(core.cveResult, null);

            // A scanner, never scanned: the last scan is read, but nothing starts on its own.
            core.refreshCve();
            jobs[1].callback(jobs[1].cmd, "scanner=vulnix\nwhitelist=\nwhitelist_error=\nscanned=0\n", "", 0);
            verify(core.cveAvailable);
            compare(jobs.length, 3);
            verify(jobs[2].cmd.endsWith("/cve' peek /run/current-system"));
            jobs[2].callback(jobs[2].cmd, "", "", 1);
            compare(jobs.length, 3);

            core.scanCve(false);
            core.scanCve(false);
            compare(jobs.length, 4);
            verify(core.isScanningCve);
            verify(jobs[3].cmd.endsWith("/cve' scan /run/current-system"));
            jobs[3].callback(jobs[3].cmd, cveScanJson(false), "", 0);
            verify(!core.isScanningCve);
            compare(core.cveResult.cves, 2);
            compare(core.cveResult.packages[0].cves[0].id, "CVE-2026-1");
            verify(core.cveStatus.scanned);

            // Scanned before and the last scan is outdated: shown at once, then scanned again.
            core.refreshCve();
            jobs[4].callback(jobs[4].cmd, "scanner=vulnix\nwhitelist=\nwhitelist_error=\nscanned=1\n", "", 0);
            jobs[5].callback(jobs[5].cmd, cveScanJson(true), "", 0);
            verify(core.cveResult.stale);
            compare(jobs.length, 7);
            verify(jobs[6].cmd.indexOf("scan /run/current-system") >= 0);
            jobs[6].callback(jobs[6].cmd, "", "vulnerability scan failed: could not download the vulnerability database from nvd.nist.gov (offline?)", 1);
            verify(core.cveResult.isError);
            verify(core.cveResult.value.indexOf("could not download") >= 0);

            core.scanCve(true);
            verify(jobs[7].cmd.endsWith(" --refresh"));
            jobs[7].callback(jobs[7].cmd, "", "", 1);

            // The settings reach the helper, and changing them forgets what was found.
            cfg.cveNixRun = true;
            cfg.cveWhitelist = "/etc/it's.toml";
            compare(core.cveStatus, null);
            compare(core.cveResult, null);
            verify(core.cveCommand("status").indexOf("NIXDATIFIER_CVE_NIX_RUN=on NIXDATIFIER_CVE_WHITELIST='/etc/it'\\''s.toml' ") === 0);
            cfg.cveNixRun = false;
            cfg.cveWhitelist = "";
            core.resetCve();
        }
        function test_preview_compares_vulnerabilities_once_scanned() {
            core.resetCve();
            const input = fixtureInput();
            core.flakeUpdates = [input];
            core.runDryPreview(input.input, input.overrideRef);
            const drv = "/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-nixos-system-host-26.11.drv";
            jobs[0].callback(jobs[0].cmd, "SUMMARY\t1\t2\t1\t1\nTOPLEVEL\t" + drv + "\nfetch\topenssl\t3.6.5\t3.6.6\nfetch\thello\t\t2.12", "", 0);
            const entry = core.dryRunCache[input.input];
            compare(entry.toplevel, drv);
            compare(entry.packages.map(p => p.name), ["openssl", "hello"]);
            // Not scanned before: only the status is read, no comparison starts.
            const cveJobs = () => jobs.filter(j => j.cmd.indexOf("/cve' ") >= 0);
            compare(cveJobs().length, 1);
            verify(cveJobs()[0].cmd.endsWith("/cve' status"));
            cveJobs()[0].callback(cveJobs()[0].cmd, "scanner=vulnix\nwhitelist=\nwhitelist_error=\nscanned=0\n", "", 0);
            compare(cveJobs().length, 1);
            compare(core.cveDeltaCache[input.input], undefined);

            // Asked for by hand (the card's button): the changed packages go to the helper.
            core.runCveDelta(input.input, false);
            compare(cveJobs().length, 2);
            const job = cveJobs()[1];
            verify(job.cmd.indexOf("printf '%s\\n' 'openssl\t3.6.5\t3.6.6\nhello\t\t2.12' | ") === 0);
            verify(job.cmd.endsWith("/cve' delta '" + drv + "'"));
            compare(core.cveDeltaCache[input.input].status, "loading");
            core.runCveDelta(input.input, false);
            compare(cveJobs().length, 2);
            job.callback(job.cmd, JSON.stringify({
                storePath: drv,
                baseScannedAt: 1,
                checkedPackages: 2,
                fixed: [
                    {
                        id: "CVE-2026-1",
                        score: 9.8,
                        severity: "critical",
                        url: "u",
                        package: "openssl",
                        fromVersion: "3.6.5",
                        toVersion: "3.6.6"
                    }
                ],
                introduced: [],
                fixedCounts: {
                    critical: 1,
                    high: 0,
                    medium: 0,
                    low: 0,
                    unknown: 0
                },
                introducedCounts: {
                    critical: 0,
                    high: 0,
                    medium: 0,
                    low: 0,
                    unknown: 0
                }
            }), "", 0);
            const delta = core.cveDeltaCache[input.input];
            compare(delta.status, "ok");
            compare(delta.toplevel, drv);
            compare(delta.fixed[0].id, "CVE-2026-1");
            verify(core.cveStatus.scanned);
            compare(updates.cveDeltaText(delta), "This update fixes 1 known vulnerability (1 critical) and introduces none.");
            compare(updates.cveDeltaPackages(delta.fixed)[0].version, "3.6.5 → 3.6.6");

            // Once scanned, the next preview compares on its own.
            core.dryRunCache = ({});
            jobs = [];
            core.runDryPreview(input.input, input.overrideRef);
            jobs[0].callback(jobs[0].cmd, "SUMMARY\t1\t2\t1\t1\nTOPLEVEL\t" + drv.replace("26.11", "26.12") + "\nfetch\topenssl\t3.6.5\t3.6.7", "", 0);
            compare(cveJobs().length, 1);
            verify(cveJobs()[0].cmd.indexOf("/cve' delta ") >= 0);
            cveJobs()[0].callback(cveJobs()[0].cmd, "", "vulnerability scan failed: offline", 1);
            compare(core.cveDeltaCache[input.input].status, "error");
            compare(core.cveDeltaCache[input.input].errorMsg, "vulnerability scan failed: offline");
            core.resetCve();
            core.dryRunCache = ({});
        }

        function doctorRows() {
            return ["about\tinfo\tThis system\tnixdatifier 2 · NixOS\t\t\t\t\t", "profiles\tok\tProfiles readable\t3 system generations\t\t\t\t\t", "flake\tfail\tFlake path\t/x has no flake.nix.\tPick your config folder.\tnixdatifier config set flake DIR\tconfigure\t\t", "nix\tfail\tNix runs\tnix --version failed.\t\t\t\tnix --version\terror: bad\\tthing\\nsecond \\\\ line"].join("\n");
        }
        function test_doctor_runs_once_and_parses_checks() {
            core.doctorResult = null;
            core.isDiagnosing = false;
            cfg.flakePath = "/x";
            core.diagnose();
            core.diagnose();
            compare(jobs.length, 1);
            verify(jobs[0].cmd.indexOf("/doctor' '/x'") >= 0);
            verify(core.isDiagnosing);
            jobs[0].callback(jobs[0].cmd, doctorRows(), "", 0);
            verify(!core.isDiagnosing);
            const r = core.doctorResult;
            compare(r.checks.length, 4);
            compare(r.failures, 2);
            compare(r.problems, 2);
            compare(r.checks[2].action, "configure");
            compare(r.checks[2].fixCommand, "nixdatifier config set flake DIR");
            compare(r.checks[3].output, "error: bad\tthing\nsecond \\ line");
            const report = core.doctorReport(r);
            verify(report.indexOf("✔ Profiles readable: 3 system generations") >= 0);
            verify(report.indexOf("✘ Flake path: /x has no flake.nix.\n    → Pick your config folder.\n      $ nixdatifier config set flake DIR") >= 0);
            verify(report.indexOf("    failed: nix --version\n    │ error: bad\tthing\n    │ second \\ line") >= 0);
            // A changed flake path checks again.
            cfg.flakePath = "/y";
            compare(jobs.length, 2);
            verify(jobs[1].cmd.indexOf("/doctor' '/y'") >= 0);
            jobs[1].callback(jobs[1].cmd, "", "boom", 1);
            verify(core.doctorResult.isError);
            compare(core.doctorResult.value, "boom");
            cfg.flakePath = "";
        }
        function test_empty_generation_list_runs_the_doctor() {
            core.doctorResult = null;
            core.isDiagnosing = false;
            core.generations = [];
            core.refreshGenerations();
            compare(jobs.length, 1);
            jobs[0].callback(jobs[0].cmd, "", "", 0);
            verify(jobs.some(j => j.cmd.indexOf("/doctor'") >= 0));
            compare(core.toasts.length, 0); // the view explains it instead
            core.isDiagnosing = false;
        }

        function test_optimise_status_estimate_and_run() {
            core.optimiseStatus = null;
            core.optimiseEstimate = null;
            core.isProbingOptimise = false;
            core.isEstimatingOptimise = false;
            core.probeOptimiseStatus();
            core.probeOptimiseStatus();
            compare(jobs.length, 1);
            verify(jobs[0].cmd.endsWith("/optimise' status"));
            jobs[0].callback(jobs[0].cmd, "auto_optimise=false\ntimer=absent\n", "", 0);
            compare(core.optimiseStatus.autoOptimise, false);
            compare(core.optimiseStatus.timer, "absent");

            core.estimateOptimise(true);
            compare(jobs.length, 2);
            verify(jobs[1].cmd.indexOf("cached 'storeusage:optimise-estimate:v1' 0 --") >= 0);
            verify(jobs[1].cmd.endsWith("/optimise' estimate"));
            jobs[1].callback(jobs[1].cmd, "paths=70000\nsampled=1000\nunlinked_files=5\nunlinked_bytes=10\nhashed_bytes=10\nduplicate_bytes=7\nestimate_bytes=490\npartial=0\nmeasured_at=5\n", "", 0);
            compare(core.optimiseEstimate.bytes, 490);
            compare(core.optimiseEstimate.sampledPaths, 1000);
            core.estimateOptimise(false);
            verify(jobs[2].cmd.indexOf(" 21600 --") >= 0);
            jobs[2].callback(jobs[2].cmd, "", "nothing in /nix/store", 1);
            verify(core.optimiseEstimate.isError);
            compare(core.optimiseEstimate.value, "nothing in /nix/store");

            compare(core.optimiseFreedBytes("x\n3415.45 MiB freed by hard-linking 1234 files"), Math.floor(3415.45 * 1048576));
            compare(core.optimiseFreedBytes("1.50 GiB freed by hard-linking 2 files"), Math.floor(1.5 * 1073741824));
            compare(core.optimiseFreedBytes("nothing"), -1);
            core.actionHistory = [
                {
                    action: "gc",
                    success: true,
                    timestamp: "2026-11-02T00:00:00Z",
                    output: "9 MiB freed"
                },
                {
                    action: "optimise",
                    success: false,
                    timestamp: "2026-11-01T00:00:00Z",
                    output: ""
                },
                {
                    action: "optimise",
                    success: true,
                    timestamp: "2026-10-01T00:00:00Z",
                    label: "Optimising Nix store · 2.00 MiB freed (3 files)",
                    output: ""
                }
            ];
            compare(core.lastOptimise.timestamp, "2026-10-01T00:00:00Z");
            compare(core.lastOptimise.freedBytes, 2097152);

            // Plain Nix: it runs without NixOS too, through the CLI like every change.
            core.isNixOS = false;
            jobs = [];
            core.executeCleanup("optimise");
            verify(core.isBusy);
            compare(jobs.length, 1);
            verify(jobs[0].cmd.indexOf("--yes") >= 0);
            verify(jobs[0].cmd.endsWith(" optimise"));
            jobs[0].callback(jobs[0].cmd, "", "4096.00 MiB freed by hard-linking 9 files", 0);
            verify(!core.isBusy);
            compare(core.optimiseEstimate, null);
            verify(core.toasts.some(t => t.msg === "Store optimised — 4.0 GB freed."));
            core.isNixOS = true;
            core.actionHistory = [];
        }

        function test_why_loads_once_and_parses_chains() {
            const pkg = {
                name: "zstd",
                type: "upgrade",
                oldVersion: "1.5.6",
                newVersion: "1.5.7",
                storeProfile: "/nix/var/nix/profiles/system-661-link"
            };
            core.whyCache = {};
            core.loadWhy(pkg, false);
            core.loadWhy(pkg, false);
            compare(jobs.length, 1);
            verify(jobs[0].cmd.indexOf("/why' '/nix/var/nix/profiles/system-661-link' 'zstd' '1.5.7'") >= 0);
            verify(jobs[0].cmd.indexOf(" all") < 0);
            const key = core.whyKey(pkg, false);
            compare(core.whyCache[key].status, "loading");
            const root = "/nix/store/" + "a".repeat(32) + "-nixos-system-host";
            const sp = "/nix/store/" + "b".repeat(32) + "-system-path";
            const lib = "/nix/store/" + "g".repeat(32) + "-zstd-1.5.7";
            jobs[0].callback(jobs[0].cmd, ["ROOT\t" + root, "TARGET\t" + lib, "CHAIN\tpackage\t" + lib + "\t" + root + "\t" + sp + "\t" + lib, "SIZE\t" + lib + "\t2048"].join("\n"), "", 0);
            const entry = core.whyCache[key];
            compare(entry.status, "ok");
            compare(entry.chains.length, 1);
            compare(entry.chains[0].kind, "package");
            compare(entry.chains[0].originName, "zstd-1.5.7");
            compare(entry.chains[0].path.map(p => p.name).join(">"), "system>system-path>zstd-1.5.7");
            compare(entry.chains[0].path[2].sizeBytes, 2048);
            compare(entry.chains[0].path[1].sizeBytes, -1);
            compare(entry.total, 1);

            core.loadWhy(pkg, true);
            compare(jobs.length, 2);
            verify(jobs[1].cmd.endsWith(" all"));
            jobs[1].callback(jobs[1].cmd, "NONE\tnot in this system closure", "", 0);
            compare(core.whyCache[core.whyKey(pkg, true)].message, "not in this system closure");
            compare(core.whyCache[core.whyKey(pkg, true)].chains.length, 0);
        }
        function test_why_errors_allow_retry_and_need_a_generation() {
            core.whyCache = {};
            core.loadWhy({
                name: "app",
                type: "added",
                newVersion: "1"
            }, false);
            compare(jobs.length, 0); // not in an installed generation
            const pkg = {
                name: "app",
                type: "removed",
                oldVersion: "1",
                newVersion: "",
                storeProfile: "/nix/var/nix/profiles/system-660-link"
            };
            core.loadWhy(pkg, false);
            verify(jobs[0].cmd.indexOf("'app' '1'") >= 0); // a removed package: its old version
            jobs[0].callback(jobs[0].cmd, "", "", 124);
            compare(core.whyCache[core.whyKey(pkg, false)].status, "error");
            verify(core.whyCache[core.whyKey(pkg, false)].message.indexOf("Timed out") >= 0);
            core.loadWhy(pkg, false);
            compare(jobs.length, 2);
        }

        function test_stale_preview_is_not_applied() {
            const input = fixtureInput();
            core.flakeUpdates = [input];
            core.runDryPreview(input.input, input.overrideRef);
            compare(jobs.length, 1);
            verify(core.isSpinning);
            const job = jobs[0];
            core.flakeEpoch++;
            core.dryRunCache = {};
            job.callback(job.cmd, "fetch\tapp\t1\t2", "", 0);
            compare(Object.keys(core.dryRunCache).length, 0);
            verify(!core.isDryRunning);
            verify(!core.isSpinning);
        }
        function test_new_revisions_invalidate_only_changed_previews() {
            core.flakeUpdates = [fixtureInput()];
            core.dryRunCache = {
                nixpkgs: {
                    status: "ok",
                    packages: []
                }
            };
            core.parseFlakeProbe("nixpkgs\tok\tabc\tghi\t0\thttps://github.com/NixOS/nixpkgs\tgithub:NixOS/nixpkgs/ghi", true);
            verify(!core.dryRunCache.nixpkgs);
        }
        function test_input_update_is_quoted_and_exits() {
            core.runFlakeUpdateInput("input's name");
            compare(jobs.length, 1);
            verify(jobs[0].cmd.indexOf("nixdatifier' ") >= 0);
            verify(jobs[0].cmd.indexOf(" update 'input'\\''s name'") >= 0);
            verify(core.isBusy);
            compare(core.updatingInputs, ["input's name"]);
            jobs[0].callback(jobs[0].cmd, "", "failure", 1);
            verify(!core.isBusy);
            compare(core.updatingInputs.length, 0);
            verify(core.toasts[0].err);
        }
        function test_several_inputs_update_in_one_command() {
            core.runFlakeUpdateInputs(["nixpkgs", "home-manager"]);
            compare(jobs.length, 1);
            verify(jobs[0].cmd.indexOf(" update 'nixpkgs' 'home-manager'") >= 0);
            compare(core.updatingInputs, ["nixpkgs", "home-manager"]);
            jobs[0].callback(jobs[0].cmd, "", "failure", 1);
            compare(core.updatingInputs.length, 0);
        }
        function test_several_inputs_join_and_leave_the_ignore_list_in_one_write() {
            cfg.ignoredInputs = "nur";
            core.flakeUpdates = [fixtureInput(), Object.assign(fixtureInput(), {
                    input: "home-manager"
                })];
            core.setInputsChecked(["nixpkgs", "home-manager"], false);
            compare(cfg.ignoredInputs, "nur,nixpkgs,home-manager");
            compare(core.flakeUpdates.length, 0);
            compare(core.skippedInputs.length, 2);
            compare(core.toasts.length, 1);
            core.setInputsChecked(["nixpkgs", "home-manager"], true);
            compare(cfg.ignoredInputs, "nur");
        }
        function test_partial_probe_replaces_only_the_rechecked_lines() {
            const raw = "nixpkgs\tunchanged\ta\ta\t1\tu\t\nnur\tignored\t\t\t\t\t\nhm\tok\tb\tc\t1\tu\t\t\t";
            const merged = core.mergeProbeLines(raw, "nur\tunchanged\td\td\t1\tu\t\nextra\tunchanged\te\te\t1\tu\t\n");
            const lines = merged.split("\n");
            compare(lines.length, 4);
            compare(lines[0], "nixpkgs\tunchanged\ta\ta\t1\tu\t");
            compare(lines[1].split("\t")[1], "unchanged");
            compare(lines[2].split("\t")[0], "hm");
            compare(lines[3].split("\t")[0], "extra");
        }
        function test_flake_check_keeps_the_input_list_apart_from_the_helper() {
            // Glued to the assignment, the helper's path became its value and bash ran `cached` (#38).
            const original = cfg.ignoredInputs;
            for (const list of ["", "nur"]) {
                cfg.ignoredInputs = list;
                jobs = [];
                core.isCheckingFlake = false;
                core.checkFlakeUpdates();
                compare(jobs.length, 1);
                verify(jobs[0].cmd.indexOf("NIXDATIFIER_IGNORE_INPUTS=" + core.shq(list) + " " + core.shq(core.scriptDir + "run") + " cached ") >= 0, jobs[0].cmd);
            }
            cfg.ignoredInputs = original;
        }
        function test_putting_inputs_back_probes_only_those() {
            cfg.ignoredInputs = "nur,hm";
            core.initialized = true;
            cfg.flakePath = "/flake";
            core._probeRaw = "nixpkgs\tunchanged\ta\ta\t1\tu\t\nnur\tignored\t\t\t\t\t\nhm\tignored\t\t\t\t\t";
            core.setInputsChecked(["nur", "hm"], true);
            compare(cfg.ignoredInputs, "");
            compare(core.pendingInputs, ["nur", "hm"]);
            compare(jobs.length, 1);
            verify(jobs[0].cmd.indexOf("NIXDATIFIER_ONLY_INPUTS='nur hm'") >= 0);
            jobs[0].callback(jobs[0].cmd, "nur\tunchanged\td\td\t1\tu\t\nhm\tunchanged\te\te\t1\tu\t\n", "", 0);
            compare(core.pendingInputs.length, 0);
            compare(core.skippedInputs.length, 0);
        }
        function test_parse_generations_detects_unregistered_test_build() {
            const stat = n => "2026-10-11 12:39:05.133214540 -0400 '/nix/var/nix/profiles/system-" + n + "-link' -> '/nix/store/" + n + "-sys'";
            core.parseGenerations(["/nix/store/162-sys", "/nix/store/161-sys", stat(162), stat(161), "current /nix/store/x-test-sys"].join("\n"));
            compare(core.activeGenNum, 162);
            compare(core.bootedGenNum, 161);
            verify(core.runningTestBuild, "current-system matching no generation is a test build");
            core.parseGenerations(["/nix/store/162-sys", "/nix/store/161-sys", stat(162), stat(161), "current /nix/store/162-sys"].join("\n"));
            verify(!core.runningTestBuild);
            core.parseGenerations(["/nix/store/162-sys", stat(162), stat(161)].join("\n"));
            compare(core.activeGenNum, 162);
            compare(core.bootedGenNum, -1);
            verify(!core.runningTestBuild, "An unresolvable current-system is not a test build");
        }
        function test_parse_generations_without_link_lines_is_not_a_test_build() {
            core.parseGenerations(["/nix/store/162-sys", "/nix/store/162-sys", "current /nix/store/162-sys"].join("\n"));
            compare(core.generations.length, 0);
            verify(!core.runningTestBuild, "no parsed generations means a parse failure, not a test build");
        }
        function test_parse_generations_accepts_stat_without_fraction_or_zone() {
            core.parseGenerations(["/nix/store/7-sys", "/nix/store/7-sys", "2026-10-11 12:39:05 '/nix/var/nix/profiles/system-7-link' -> '/nix/store/7-sys'"].join("\n"));
            compare(core.activeGenNum, 7);
        }
        function test_terminal_completion_tracks_exit_not_generations() {
            core.runCustomCommand("false", "Test");
            verify(core.isBusy);
            verify(core.isSpinning);
            jobs[0].callback(jobs[0].cmd, "", "command failed", 7);
            verify(!core.isBusy);
            verify(core.toasts[0].err);
            verify(core.toasts[0].msg.indexOf("7") >= 0);
        }
        function test_protected_generations_and_disabled_live_switch() {
            core.executeAction(660, "delete");
            core.executeAction(661, "delete");
            cfg.enableLiveSwitch = false;
            core.executeAction(659, "switch");
            cfg.enableLiveSwitch = true;
            compare(jobs.length, 0);
        }
        function test_devenv_output_is_parsed() {
            const text = "dir=/p/app\nname=app\ndirenv=2.37.1\nenvrc_path=/p/app/.envrc\nenvrc_state=blocked\n" + "envrc_uses=use flake,dotenv\ncache_dir=\ncache_mtime=\ncache_size=\nfiles=flake.nix,.envrc\n" + "description=Demo\nlock_inputs=1\nlock_oldest=100\nlock_newest=100\ndevshells=ok\n" + "\x1euse flake\x1enixpkgs\tgithub\tNixOS/nixpkgs\tnixos-unstable\tabc1234\t100\t\x1edefault\nci";
            const r = core.parseDevEnv(text);
            compare(r.name, "app");
            compare(r.envrcState, "blocked");
            compare(r.envrcUses, ["use flake", "dotenv"]);
            compare(r.files, ["flake.nix", ".envrc"]);
            compare(r.cacheTime, 0);
            compare(r.inputs.length, 1);
            compare(r.inputs[0].source, "NixOS/nixpkgs");
            compare(r.inputs[0].rev, "abc1234");
            compare(r.inputs[0].modified, 100);
            compare(r.shells, ["default", "ci"]);
            compare(r.shellsState, "loading");
        }
        function test_devenv_shows_result_before_shells_arrive() {
            core.isProbingDevEnv = false;
            core.probeDevEnv("/p/app");
            const meta = "dir=/p/app\nname=app\nenvrc_state=allowed\nfiles=flake.nix\n";
            jobs[0].callback(jobs[0].cmd, meta + "\x1e\x1e\x1e", "", 0);
            // The fast result is already visible while the flake evaluates.
            compare(core.devEnvResult.name, "app");
            compare(core.devEnvResult.shellsState, "loading");
            compare(jobs.length, 2);
            verify(jobs[1].cmd.indexOf("shells") >= 0);
            jobs[1].callback(jobs[1].cmd, "default\nci\n", "", 0);
            compare(core.devEnvResult.shellsState, "ok");
            compare(core.devEnvResult.shells, ["default", "ci"]);
        }
        function test_devenv_shells_failure_is_not_an_empty_list() {
            core.isProbingDevEnv = false;
            core.probeDevEnv("/p/app");
            jobs[0].callback(jobs[0].cmd, "dir=/p/app\nname=app\nfiles=flake.nix\n\x1e\x1e\x1e", "", 0);
            jobs[1].callback(jobs[1].cmd, "", "", 3);
            compare(core.devEnvResult.shellsState, "unavailable");
        }
        function test_devenv_without_a_flake_skips_shell_evaluation() {
            core.isProbingDevEnv = false;
            core.probeDevEnv("/p/plain");
            jobs[0].callback(jobs[0].cmd, "dir=/p/plain\nname=plain\nfiles=.envrc\n\x1e\x1e\x1e", "", 0);
            compare(jobs.length, 1);
            compare(core.devEnvResult.shellsState, "none");
        }
        function test_health_output_is_parsed() {
            const text = "nixos=1\nrelease=26.05\neol=2026-12-31\nreboot_required=1\nkernel_running=7.2.7\nkernel_next=7.2.8\n" + "boot_total_kb=1000\nboot_avail_kb=100\nnix=nix (Nix) 2.34.0\nhm_generations=3\nhm_newest=100\n" + "\x1esystem\tsshd.service\nuser\tmine.service\n\x1ehttps://a.example\tok\t120\nhttps://b.example\tunreachable\t3000";
            const h = core.parseHealth(text);
            verify(h.nixos);
            verify(h.rebootRequired);
            compare(h.bootEntries, -1);
            compare(h.bootAvailKb, 100);
            compare(h.hmGenerations, 3);
            compare(h.failedUnits.length, 2);
            compare(h.failedUnits[1].scope, "user");
            compare(h.caches[1].status, "unreachable");
            compare(h.caches[0].ms, 120);
        }
        function test_failed_path_and_service_are_one_problem() {
            const text = "nixos=1\n\x1euser\tw.path\tunit-start-limit-hit\tStart request repeated too quickly.\n" + "user\tw.service\tstart-limit-hit\tFailed to start W\n" + "user\tother.service\texit-code\tUnable to acquire bus name\n" + "system\tw.path\tsuccess\t\n\x1e";
            const units = core.parseHealth(text).failedUnits;
            // user w.path folds into user w.service; the system w.path has no service and stays.
            compare(units.length, 3);
            compare(units[0].name, "w.service");
            verify(units[0].paired);
            compare(units[0].result, "start-limit-hit");
            compare(units[0].command, "systemctl --user status w.service");
            compare(units[1].name, "other.service");
            verify(!units[1].paired);
            compare(units[2].command, "systemctl status w.path");
        }
        function test_devenv_actions_run_the_right_commands() {
            core.devEnvAction("allow", "/p/it's");
            verify(jobs[0].cmd.indexOf("direnv allow") === 0);
            verify(jobs[0].cmd.indexOf("'/p/it'\\''s'") > 0);
            jobs[0].callback(jobs[0].cmd, "", "", 0);
            core.isProbingDevEnv = false;
            jobs = [];
            core.devEnvAction("update", "/p/app");
            verify(jobs[0].cmd.indexOf("nix flake update") > 0);
            jobs = [];
            core.devEnvAction("rm-rf", "/p/app");
            compare(jobs.length, 0);
        }
        function test_devenv_probe_failure_is_an_error() {
            core.isProbingDevEnv = false;
            core.probeDevEnv("/nope");
            verify(core.isProbingDevEnv);
            jobs[0].callback(jobs[0].cmd, "", "ERROR: not a directory", 2);
            verify(core.devEnvResult.isError);
            verify(core.devEnvResult.value.indexOf("not a directory") >= 0);
            verify(!core.isProbingDevEnv);
        }
        function test_devenv_discovery_lists_projects() {
            core.discoverDevEnvs();
            jobs[0].callback(jobs[0].cmd, "/home/me/app\tallowed\n/home/me/other\tdenied\n", "", 0);
            compare(core.devEnvProjects.length, 2);
            compare(core.devEnvProjects[0].name, "app");
            compare(core.devEnvProjects[1].state, "denied");
        }
        function test_impermanence_detection_output_is_parsed() {
            const text = "volatile\tyes\tfresh\nrootfs\tbtrfs\npersist\t/persist\tbind\t3\tbtrfs\t1000\t400\t600\n" + "mount\t/home\tbtrfs\t2000\t100\t1900\nentry\td\t/var/lib/bluetooth\t/persist/var/lib/bluetooth\n";
            const r = core.parseImpermanence(text);
            verify(r.detected);
            verify(r.volatile);
            compare(r.volatileWhy, "fresh");
            compare(r.areas.length, 2);
            compare(r.areas[0].binds, 3);
            compare(r.areas[0].avail, 600);
            compare(r.areas[1].kind, "mount");
            compare(r.entries[0].source, "/persist/var/lib/bluetooth");
            verify(!core.parseImpermanence("volatile\tno\t\nrootfs\text4\n").detected);
        }
        function test_impermanence_listing_keeps_escaped_paths_for_actions() {
            const text = "D\t/persist/home/u\t/persist\t5000\t12\t1700000000\n" + "C\td\t4000\t10\t1700000000\t1690000000\t755\tu\th\t\t.cache\n" + "C\tf\t1000\t1\t1600000000\t1600000000\t644\tu\tc\t\tbad\\x0aname\n";
            const l = core.parseImpermanenceListing(text);
            compare(l.dir, "/persist/home/u");
            compare(l.items.length, 2);
            compare(l.items[0].name, ".cache");
            compare(l.items[1].name, "bad\nname");
            // The path handed back to the helper stays in its escaped form.
            compare(l.items[1].path, "/persist/home/u/bad\\x0aname");
            compare(UI.Theme.unescapePath("a\\\\b\\x41"), "a\\bA");
        }
        function test_impermanence_commands_are_quoted_and_cached() {
            core.impermanence = core.parseImpermanence("volatile\tyes\ttmpfs\npersist\t/persist\tbind\t2\text4\t1\t1\t1\n");
            cfg.impermanencePaths = "/mnt/it's";
            core.listImpermanence("", false);
            compare(jobs.length, 1);
            verify(jobs[0].cmd.indexOf("/run'") > 0);
            verify(jobs[0].cmd.indexOf("cached impermanence 600") > 0);
            verify(jobs[0].cmd.indexOf(" list '/mnt/it'\\''s' '/persist'") > 0);
            core.scanImpermanence(true);
            verify(jobs[1].cmd.indexOf("cached impermanence 0") > 0);
            verify(jobs[1].cmd.indexOf(" scan ") > 0);
            verify(jobs[1].cmd.indexOf("NIXDATIFIER_IMP_ALL") < 0);
            // Data disks are opt-in, and part of the cache key when chosen.
            jobs[1].callback(jobs[1].cmd, "", "", 0);
            cfg.impermanenceAllDisks = true;
            core.scanImpermanence(true);
            verify(jobs[2].cmd.indexOf("-- env NIXDATIFIER_IMP_ALL=1 ") > 0);
            jobs[2].callback(jobs[2].cmd, "", "", 0);
            cfg.impermanenceAllDisks = false;
            core.cancelImpermanenceListing();
            cfg.impermanencePaths = "";
        }
        function test_impermanence_scan_and_cleanup_output_is_parsed() {
            const scan = core.parseImpermanenceScan("meta\tscope\t\t/persist,/home\nmeta\tclamav\t/usr/bin/clamscan\tavailable\n" + "high\tSuspicious command\t/persist/a.desktop\tExec=curl x | sh\nlow\tRuns automatically\t\t\n");
            verify(scan.clamav);
            compare(scan.scope, "/persist,/home");
            compare(scan.findings.length, 2);
            compare(scan.findings[0].severity, "high");
            compare(scan.findings[0].detail, "Exec=curl x | sh");
            const c = core.parseImpermanenceCleanup("M\t1000\t180\nT\tRotated log\t10\t5\t/p/a.gz\nT\tApplication cache\t900\t5\t/p/.cache/x\n" + "S\td\t500\t3\t10\t/p/old\n", 180);
            compare(c.cutoff, 1000);
            compare(c.temp[0].size, 900);
            compare(c.stale[0].count, 3);
        }
        function test_impermanence_removal_retries_with_pkexec_only_when_asked() {
            cfg.usePkexec = true;
            core.removeImpermanencePath("/persist/home/u/x", "x");
            compare(jobs.length, 1);
            verify(jobs[0].cmd.indexOf(" remove ") > 0);
            verify(jobs[0].cmd.indexOf("pkexec") < 0);
            jobs[0].callback(jobs[0].cmd, "", "", 77);
            compare(jobs.length, 2);
            verify(jobs[1].cmd.indexOf("pkexec ") === 0);
            jobs[1].callback(jobs[1].cmd, "removed\n", "", 0);
            verify(!core.isRemovingImpermanence);
            cfg.usePkexec = false;
            jobs = [];
            core.removeImpermanencePath("/persist/home/u/y", "y");
            jobs[0].callback(jobs[0].cmd, "", "", 77);
            verify(!core.isRemovingImpermanence);
            compare(core.toasts[core.toasts.length - 1].err, true);
            cfg.usePkexec = true;
        }
        function test_impermanence_refresh_replaces_remembered_subfolders() {
            core._impListCache = ({});
            // The child was walked on its own and knows one level more.
            core.listImpermanence("/p/home/u", false);
            jobs[0].callback(jobs[0].cmd, "D\t/p/home/u\t/p\t300\t2\t5\n" + "C\td\t300\t2\t5\t5\t755\tu\t\t\told\n", "", 0);
            core.closeImpermanenceFolder();
            // A refresh of the parent sees the child without "old" any more.
            core.listImpermanence("/p/home", true);
            jobs[jobs.length - 1].callback(jobs[jobs.length - 1].cmd, "D\t/p/home\t/p\t100\t1\t5\n" + "C\td\t100\t1\t5\t5\t755\tu\t\t\tu\n" + "G\tu\tf\t100\t1\t5\t5\t644\tu\t\t\tnew\n", "", 0);
            const count = jobs.length;
            core.listImpermanence("/p/home/u", false);
            compare(jobs.length, count);
            compare(core.impermanenceListing.items.length, 1);
            compare(core.impermanenceListing.items[0].label, "new");
            core._impListCache = ({});
        }
        function test_impermanence_delete_does_not_reopen_a_left_folder() {
            core._impListCache = ({});
            core.expanded = true;
            core.activeViewMode = "impermanence";
            core.listImpermanence("/p/home", false);
            jobs[0].callback(jobs[0].cmd, "D\t/p/home\t/p\t10\t1\t5\n" + "C\td\t10\t1\t5\t5\t755\tu\t\t\tx\n", "", 0);
            core.closeImpermanenceFolder();
            cfg.usePkexec = false;
            core.removeImpermanencePaths([
                {
                    path: "/p/home/x",
                    name: "x"
                }
            ]);
            const removal = jobs.filter(j => j.cmd.indexOf(" remove ") > 0)[0];
            removal.callback(removal.cmd, "removed\n", "", 0);
            const invalidate = jobs.filter(j => j.cmd.indexOf(" invalidate impermanence") > 0)[0];
            const before = jobs.length;
            invalidate.callback(invalidate.cmd, "", "", 0);
            verify(!jobs.slice(before).some(j => j.cmd.indexOf(" list ") > 0));
            cfg.usePkexec = true;
            core.activeViewMode = "timeline";
        }
        function test_impermanence_failed_delete_still_invalidates_caches() {
            core._impListCache = ({
                    "/p/home": {
                        at: Date.now(),
                        listing: {
                            dir: "/p/home",
                            items: [],
                            children: {}
                        }
                    }
                });
            cfg.usePkexec = false;
            core.removeImpermanencePaths([
                {
                    path: "/p/home/half",
                    name: "half"
                }
            ]);
            const removal = jobs.filter(j => j.cmd.indexOf(" remove ") > 0)[0];
            // Part of it went before a permission error stopped the rest.
            removal.callback(removal.cmd, "", "ERROR: could not remove everything", 1);
            compare(Object.keys(core._impListCache).length, 0);
            verify(jobs.some(j => j.cmd.indexOf(" invalidate impermanence") > 0));
            cfg.usePkexec = true;
        }
        function test_impermanence_folder_cache_is_bounded_by_rows() {
            core._impListCache = ({});
            const big = n => {
                let out = "";
                for (let i = 0; i < n; i++)
                    out += "C\tf\t1\t0\t5\t5\t644\tu\t\t\tf" + i + "\n";
                return out;
            };
            // Three folders of 25 000 rows: only two fit in 60 000.
            for (const d of ["/p/a", "/p/b", "/p/c"]) {
                core.listImpermanence(d, true);
                const job = jobs[jobs.length - 1];
                job.callback(job.cmd, "D\t" + d + "\t/p\t1\t1\t1\n" + big(25000), "", 0);
                wait(2);
            }
            const kept = Object.keys(core._impListCache);
            verify(kept.indexOf("/p/c") >= 0, "what was just measured stays");
            verify(kept.indexOf("/p/a") < 0, "the oldest goes first");
            compare(kept.length, 2);
            core.closeImpermanenceFolder();
            core._impListCache = ({});
            // Huge folders say how much is left out.
            const l = core.parseImpermanenceListing("D\t/p\t/p\t1\t1\t1\nR\t5\t123\n");
            compare(l.moreCount, 5);
            compare(l.moreBytes, 123);
        }
        function test_impermanence_failed_removal_states_are_bounded() {
            core.impermanenceRemovalStates = ({});
            for (let i = 0; i < 250; i++)
                core.setImpermanenceRemovalState("/p/x" + i, "failed", "no");
            const keys = Object.keys(core.impermanenceRemovalStates);
            compare(keys.length, 200);
            verify(keys.indexOf("/p/x249") >= 0);
            verify(keys.indexOf("/p/x0") < 0);
            core.impermanenceRemovalStates = ({});
        }
        function test_impermanence_sizes_keep_unknown_apart_from_zero() {
            const s = core.parseImpermanenceSizes("E\td\t0\t0\t/gone\t/p/gone\tfailed\n" + "E\td\t50\t1\t/half\t/p/half\tpartial\n" + "E\td\t9\t1\t/old\t/p/old\n");
            compare(s["/gone"].status, "failed");
            compare(s["/half"].status, "partial");
            // Output of older helpers has no status; it was complete.
            compare(s["/old"].status, "ok");
            const listing = core.parseImpermanenceListing("D\t/p\t/p\t1\t1\t1\nP\t3\n");
            verify(listing.partial);
            const c = core.parseImpermanenceCleanup("M\t1\t180\nT\tApplication cache\t9\t5\t/p/c\tpartial\n", 180);
            verify(c.temp[0].partial);
        }
        function test_impermanence_listing_steps_down_and_back_without_new_walks() {
            core._impListCache = ({});
            core.listImpermanence("/p/home", false);
            compare(jobs.length, 1);
            verify(core.isListingImpermanence);
            jobs[0].callback(jobs[0].cmd, "D\t/p/home\t/p\t300\t3\t5\n" + "C\td\t300\t3\t5\t5\t755\tu\t\t\tu\n" + "G\tu\td\t200\t2\t5\t5\t755\tu\th\t\t.cache\n" + "G\tu\tf\t100\t1\t5\t5\t644\tu\t\t\tnotes\n", "", 0);
            compare(core.impermanenceListing.items.length, 1);
            // One level down comes from the same walk.
            core.listImpermanence("/p/home/u", false);
            compare(jobs.length, 1);
            compare(core.impermanenceListing.dir, "/p/home/u");
            compare(core.impermanenceListing.items.length, 2);
            compare(core.impermanenceListing.items[0].path, "/p/home/u/.cache");
            compare(core.impermanenceListing.total, 300);
            // And back up is remembered.
            core.listImpermanence("/p/home", false);
            compare(jobs.length, 1);
            compare(core.impermanenceListing.dir, "/p/home");
            // Two levels down needs a walk; leaving before it ends stops it.
            core.listImpermanence("/p/home/u/.cache", false);
            compare(jobs.length, 2);
            core.cancelImpermanenceListing();
            verify(!core.isListingImpermanence);
            compare(jobs.length, 3);
            verify(jobs[2].cmd.indexOf(" cancel-list ") > 0);
            // The stopped walk reporting back changes nothing.
            jobs[1].callback(jobs[1].cmd, "", "", 143);
            compare(core.impermanenceListing.dir, "/p/home");
            core._impListCache = ({});
        }
        function test_impermanence_batch_removal_runs_one_after_another() {
            cfg.usePkexec = false;
            core.removeImpermanencePaths([
                {
                    path: "/persist/home/u/.cache/a",
                    name: "a"
                },
                {
                    path: "/persist/home/u/.cache/b",
                    name: "b"
                }
            ]);
            compare(jobs.length, 1);
            verify(core.isRemovingImpermanence);
            compare(core.impermanenceRemovalStates["/persist/home/u/.cache/a"].state, "deleting");
            compare(core.impermanenceRemovalStates["/persist/home/u/.cache/b"].state, "queued");
            // Asking for an already queued path must not delete it twice.
            core.removeImpermanencePaths([
                {
                    path: "/persist/home/u/.cache/b",
                    name: "b"
                }
            ]);
            // Asked for while the first batch runs: joins the queue.
            core.removeImpermanencePaths([
                {
                    path: "/persist/home/u/.cache/c",
                    name: "c"
                }
            ]);
            compare(jobs.length, 1);
            core.impermanenceCleanup = core.parseImpermanenceCleanup("M\t1\t180\nT\tApplication cache\t9\t5\t/persist/home/u/.cache/a\nT\tApplication cache\t9\t5\t/persist/home/u/.cache/z\n", 180);
            jobs[0].callback(jobs[0].cmd, "removed\n", "", 0);
            let removals = jobs.filter(j => j.cmd.indexOf(" remove ") > 0);
            compare(removals.length, 2);
            verify(removals[1].cmd.indexOf(".cache/b") > 0);
            compare(core.impermanenceRemovalStates["/persist/home/u/.cache/a"].state, "deleted");
            compare(core.impermanenceRemovalStates["/persist/home/u/.cache/b"].state, "deleting");
            removals[1].callback(removals[1].cmd, "", "ERROR: already gone", 2);
            verify(core.isRemovingImpermanence);
            removals = jobs.filter(j => j.cmd.indexOf(" remove ") > 0);
            compare(removals.length, 3);
            removals[2].callback(removals[2].cmd, "removed\n", "", 0);
            verify(!core.isRemovingImpermanence);
            compare(core.impermanenceRemovalStates["/persist/home/u/.cache/b"].state, "failed");
            compare(core.impermanenceRemovalStates["/persist/home/u/.cache/b"].message, "already gone");
            verify(core.impermanenceRemovalStates["/persist/home/u/.cache/a"] === undefined);
            const toast = core.toasts[core.toasts.length - 1];
            verify(toast.err);
            verify(toast.msg.indexOf("2 of 3") >= 0);
            // What is gone leaves the analysis without running it again.
            compare(core.impermanenceCleanup.temp.length, 1);
            verify(!jobs.some(j => j.cmd.indexOf(" cleanup ") > 0));
            core.impermanenceCleanup = null;
            cfg.usePkexec = true;
        }
        function test_disk_refresh_during_measurement_discards_old_snapshot() {
            core.diskStoreBytes = 40;
            core.probeDiskUsage(false);
            core.probeDiskUsage(true);
            core.probeDiskUsage(true);
            compare(jobs.length, 1);
            jobs[0].callback(jobs[0].cmd, "100\x1e20\x1e500\x1e1700000000", "", 0);
            compare(core.diskStoreBytes, 40);
            compare(jobs.length, 2);
            verify(jobs[1].cmd.indexOf("cached disk:nar-v1 0") > 0);
            jobs[1].callback(jobs[1].cmd, "80\x1e10\x1e520\x1e" + Math.floor(Date.now() / 1000), "", 0);
            compare(core.diskStoreBytes, 80);
            compare(core.diskReclaimableBytes, 10);
            compare(core.diskFreeBytes, 520);
            verify(!core._diskProbeRunning);
            core.probeDiskUsage(false);
            compare(jobs.length, 2);
        }
        function test_store_measurement_can_be_switched_off() {
            core._diskProbeRunning = false;
            const original = cfg.measureStore;
            cfg.measureStore = false;
            jobs = [];
            core.probeDiskUsage(true);
            compare(jobs.length, 1);
            verify(jobs[0].cmd.indexOf("diskusage") > 0 && jobs[0].cmd.indexOf(" --free") > 0, jobs[0].cmd);
            verify(jobs[0].cmd.indexOf("disk:nar-v1") < 0, jobs[0].cmd);
            // The Measure button still walks the store once.
            jobs = [];
            core._lastDiskRequestMs = 0;
            core.probeDiskUsage(true, true);
            compare(jobs.length, 1);
            verify(jobs[0].cmd.indexOf("cached disk:nar-v1 0") > 0, jobs[0].cmd);
            jobs[0].callback(jobs[0].cmd, "100\x1e20\x1e500\x1e" + Math.floor(Date.now() / 1000), "", 0);
            compare(core.diskStoreBytes, 100);
            cfg.measureStore = original;
        }
        function test_disk_errors_preserve_last_measurement_and_allow_retry() {
            core.diskStoreBytes = 100;
            core.diskReclaimableBytes = 25;
            core.diskFreeBytes = 500;
            core.probeDiskUsage(true);
            jobs[0].callback(jobs[0].cmd, "", "daemon unavailable", 1);
            compare(core.diskReclaimableBytes, 25);
            compare(core.diskFreeBytes, 500);
            compare(core.diskUsageError, "daemon unavailable");
            core.probeDiskUsage(true);
            let probes = jobs.filter(j => j.cmd.indexOf("cached disk:nar-v1") >= 0);
            probes[1].callback(probes[1].cmd, "oops\x1e0\x1e500", "", 0);
            compare(core.diskStoreBytes, 100);
            verify(core.diskUsageError !== "");
            core.probeDiskUsage(true);
            probes = jobs.filter(j => j.cmd.indexOf("cached disk:nar-v1") >= 0);
            probes[2].callback(probes[2].cmd, "100\x1e0\x1e500", "", 0);
            compare(core.diskReclaimableBytes, 0);
            compare(core.diskUsageError, "");
        }
        function test_cached_store_sizes_refresh_free_space_without_another_graph_walk() {
            core.probeDiskUsage(false);
            jobs[0].callback(jobs[0].cmd, "100\x1e25\x1e500\x1e1700000000", "", 0);
            compare(jobs.length, 2);
            verify(jobs[1].cmd.endsWith("/diskusage' --free"));
            jobs[1].callback(jobs[1].cmd, "700", "", 0);
            compare(core.diskFreeBytes, 700);
            compare(core.diskStoreBytes, 100);
            compare(core.diskReclaimableBytes, 25);
        }
        function test_hidden_window_defers_forced_disk_work() {
            core.autoStart = true;
            core.expanded = false;
            core.probeDiskUsage(true);
            compare(jobs.length, 0);
            verify(core._diskProbeDirty);
            core.autoStart = false;
            core.probeDiskUsage(false);
            compare(jobs.length, 1);
            verify(jobs[0].cmd.indexOf("cached disk:nar-v1 0") > 0);
            jobs[0].callback(jobs[0].cmd, "1\x1e0\x1e2", "", 0);
        }
        function test_failed_gc_refreshes_partially_changed_store_and_profiles() {
            core.executeCleanup("gc-14d");
            compare(jobs.length, 1);
            verify(jobs[0].cmd.indexOf("nixdatifier' ") > 0);
            verify(jobs[0].cmd.indexOf("gc --older-than 14d") > 0);
            jobs[0].callback(jobs[0].cmd, "", "collection failed after pruning profiles", 1);
            verify(!core.isBusy);
            verify(jobs.some(j => j.cmd.indexOf("/generations'") > 0));
            verify(jobs.some(j => j.cmd.indexOf("cached disk:nar-v1 0") > 0));
            verify(core.toasts[core.toasts.length - 1].err);
        }
        function test_disk_inspection_busy_request_preserves_result() {
            core.storeUsageResult = {
                isError: false,
                path: "previous"
            };
            core.isProbingStoreUsage = true;
            core.probeStoreUsage("/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-app");
            compare(core.storeUsageResult.path, "previous");
            compare(jobs.length, 0);
            core.isProbingStoreUsage = false;
        }
        function test_folder_measurement_repeats_after_delete_during_probe() {
            core.isMeasuringImpermanence = false;
            core.measureImpermanence(false);
            core.measureImpermanence(true);
            jobs[0].callback(jobs[0].cmd, "E\td\t100\t1\t/home/u\t/p/home/u\n", "", 0);
            compare(jobs.length, 2);
            verify(jobs[1].cmd.indexOf("cached impermanence 0") > 0);
            jobs[1].callback(jobs[1].cmd, "E\td\t40\t2\t/home/u\t/p/home/u\n", "", 0);
            compare(core.impermanenceSizes["/home/u"].size, 40);
        }
        function test_folder_disk_cache_hit_still_stops_previous_walk() {
            core._impListCache = ({});
            core.listImpermanence("/persist/a", false);
            core.listImpermanence("/persist/b", false);
            compare(jobs.length, 2);
            verify(jobs[1].cmd.indexOf(" cancel-list ") < jobs[1].cmd.indexOf(" cached impermanence "));
            verify(jobs[1].cmd.indexOf(" && ") > 0);
            jobs[0].callback(jobs[0].cmd, "", "cancelled", 143);
            verify(core.isListingImpermanence);
            jobs[1].callback(jobs[1].cmd, "D\t/persist/b\t/persist\t0\t0\t0\n", "", 0);
            compare(core.impermanenceListing.dir, "/persist/b");
        }
        function test_folder_snapshot_cache_is_bounded_after_large_listing() {
            core._impListCache = ({});
            const listing = {
                dir: "/persist",
                area: "/persist",
                items: [],
                children: {}
            };
            for (let i = 0; i < 400; ++i) {
                listing.items.push({
                    kind: "d",
                    label: "f" + i,
                    path: "/persist/f" + i,
                    size: 0,
                    count: 0,
                    newest: 0
                });
                listing.children["f" + i] = [];
            }
            core._rememberListing(listing);
            compare(Object.keys(core._impListCache).length, 300);
            core._rememberListing({
                dir: "/persist/another",
                area: "/persist",
                items: [],
                children: {}
            });
            compare(Object.keys(core._impListCache).length, 300);
            verify(core._impListCache["/persist/another"] !== undefined);
        }
        function test_idle_widget_releases_remembered_folders() {
            core._impListCache = ({});
            const listing = {
                isError: false,
                dir: "/persist",
                area: "/persist",
                items: [
                    {
                        kind: "d",
                        label: "a",
                        path: "/persist/a",
                        size: 5,
                        count: 1,
                        newest: 1
                    }
                ],
                children: {
                    a: [
                        {
                            kind: "f",
                            label: "x",
                            path: "/persist/a/x",
                            size: 1
                        }
                    ]
                }
            };
            core._rememberListing(listing);
            core.impermanenceListing = listing;
            const timer = findChild(core, "impermanenceReleaseTimer");
            core.expanded = true;
            verify(!timer.running, "A popup that is open keeps what it shows");
            core.expanded = false;
            verify(timer.running, "A closed popup lets the remembered folders go after a while");
            core.releaseImpermanenceMemory();
            compare(Object.keys(core._impListCache).length, 0);
            compare(core.impermanenceListing.items.length, 1, "The folder on screen keeps its own rows");
            compare(Object.keys(core.impermanenceListing.children).length, 0);
            verify(!timer.running, "Nothing is left to release");
        }
        function test_rebuild_progress_shows_counts_and_fraction() {
            core.isRebuilding = false;
            compare(core.rebuildFraction, -1);
            core.rebuildState = {
                exists: true,
                running: true,
                phase: "building",
                built: 2,
                toBuild: 6,
                fetched: 1,
                toFetch: 2,
                downloadBytes: 0
            };
            verify(core.rebuildRunning, "A rebuild started elsewhere shows as running");
            compare(core.rebuildFraction, 3 / 8);
            verify(core.rebuildProgressLabel.indexOf("2/6") >= 0);
            verify(core.rebuildProgressLabel.indexOf("1/2") >= 0);
            compare(core.busyLabel, core.rebuildProgressLabel);
            core.rebuildState = {
                exists: true,
                running: false,
                exitCode: 0,
                phase: "done"
            };
            verify(!core.rebuildRunning);
            core.rebuildState = null;
        }
        function test_rebuild_runs_through_the_cli_and_reports_failure() {
            cfg.rebuildOutput = "panel";
            core.startRebuild("boot");
            verify(core.isBusy);
            verify(core.isRebuilding);
            verify(jobs[0].cmd.indexOf("nixdatifier") >= 0);
            verify(jobs[0].cmd.indexOf("--yes") >= 0);
            verify(jobs[0].cmd.indexOf(" rebuild boot") >= 0);
            verify(jobs[0].cmd.indexOf("/terminal") < 0, "The output panel does not open a terminal");
            core.startRebuild("switch");
            compare(jobs.length, 1, "A second rebuild waits for the first");
            jobs[0].callback(jobs[0].cmd, "", "boom", 1);
            verify(!core.isBusy);
            verify(!core.isRebuilding);
            verify(core.toasts[core.toasts.length - 1].err);
            core.toasts = [];
            cfg.rebuildOutput = "terminal";
            jobs = [];
            core.startRebuild("test");
            verify(jobs[0].cmd.indexOf("/terminal") >= 0, "Terminal output uses the terminal wrapper");
            verify(jobs[0].cmd.indexOf("rebuild test") >= 0);
            jobs[0].callback(jobs[0].cmd, "", "", 0);
            verify(!core.isBusy);
            core.startRebuild("nonsense");
            verify(!core.isBusy, "Unknown modes are ignored");
        }
        function test_hash_error_is_not_success() {
            core.runHashProbe("url", "https://example.invalid");
            jobs[0].callback(jobs[0].cmd, "", "network error", 1);
            verify(core.hashResult.isError);
            verify(!core.isProbingHash);
        }
    }
}
