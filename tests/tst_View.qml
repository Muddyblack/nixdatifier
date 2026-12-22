import QtQuick
import QtTest
import "../package/contents/ui" as App
import "../package/contents/ui/shared" as UI

Item {
    id: host
    width: 700
    height: 1000
    property bool holdTerminal: false
    property var terminalJobs: []
    App.Settings {
        id: cfg
        showNotifications: false
        showPackageIcons: false
        enableMotion: true
    }
    Component {
        id: executor
        QtObject {
            function exec(cmd, cb) {
                if (host.holdTerminal && cmd.indexOf("/terminal'") >= 0) {
                    host.terminalJobs.push({
                        cmd: cmd,
                        callback: cb
                    });
                    return;
                }
                Qt.callLater(function () {
                    cb(cmd, "", "", 0);
                });
            }
        }
    }
    App.Engine {
        id: core
        settings: cfg
        executor: executor
        autoStart: false
        expanded: true
    }
    App.ApplicationView {
        id: app
        anchors.fill: parent
        engine: core
    }
    Component {
        id: spyComponent
        SignalSpy {}
    }
    SignalSpy {
        id: commandSpy
        target: app
        signalName: "runCommand"
    }
    TestCase {
        name: "SharedView"
        when: windowShown
        function test_persistent_folders_tab_appears_only_when_detected() {
            core.impermanence = core.emptyImpermanence;
            const navigation = findChild(app, "tab-impermanence");
            verify(!navigation.visible);
            verify(!app.tools.some(t => t.key === "impermanence"));
            core.impermanence = core.parseImpermanence("volatile\tyes\ttmpfs\npersist\t/persist\tbind\t2\text4\t1000\t500\t500\n");
            verify(navigation.visible);
            verify(!app.tools.some(t => t.key === "impermanence"));
            wait(50);
            mouseClick(navigation);
            compare(core.activeViewMode, "impermanence");
            verify(navigation.selected);
            tryVerify(() => findChild(app, "impermanenceTab") && findChild(app, "impermanenceTab").visible);
            verify(!findChild(app, "pageLoading").visible);
            verify(!app.inTools);
            compare(app.activeTool, null);
            verify(!findChild(app, "toolsOverlay").visible);
            const content = findChild(app, "impermanenceTab");
            verify(content.visible);
            compare(content.parent.parent.objectName, "viewBody"); // inside its LazyPage
        }
        function test_persistent_folders_tab_shows_folders_findings_and_confirms_deletes() {
            core.impermanence = core.parseImpermanence("volatile\tyes\ttmpfs\npersist\t/persist\tbind\t1\text4\t1000\t500\t500\nentry\td\t/home/u/.ssh\t/persist/home/u/.ssh\n");
            core.impermanenceListing = core.parseImpermanenceListing("D\t/persist/home/u\t/persist\t5000\t12\t1700000000\n" + "C\td\t4000\t10\t1700000000\t1700000000\t755\tu\th\t\t.cache\n" + "C\td\t1000\t2\t1700000000\t1700000000\t700\tu\th\t\t.ssh\n");
            core.activeViewMode = "impermanence";
            tryVerify(() => findChild(app, "impermanenceTab") && findChild(app, "impermanenceTab").visible);
            const tab = findChild(app, "impermanenceTab");
            verify(tab.visible);
            compare(tab.shownItems.length, 2);
            // Kept folders › /persist › home › u
            compare(tab.crumbs.length, 4);
            compare(tab.crumbs[0].path, "");
            // Entries bound by the configuration cannot be deleted from here.
            verify(tab.isBound(tab.shownItems[1]));
            verify(!tab.isBound(tab.shownItems[0]));
            // Filters say what they mean: executables and permissions are separate.
            tab.filter = "perms";
            compare(tab.shownItems.length, 0);
            tab.filter = "hidden";
            compare(tab.shownItems.length, 2);
            tab.filter = "all";
            // Rows remain visible until the helper confirms deletion.
            tab.setLens("folders");
            tab.toggleSelected(tab.shownItems[0], "item");
            compare(tab.selectedCount, 1);
            verify(findChild(app, "impermanenceSelectionBar").visible);
            tab.reviewing = true;
            tab.deleteSelected();
            compare(tab.selectedCount, 0);
            compare(tab.shownItems.length, 2);
            compare(tab.removalFor(tab.shownItems[0].path).state, "deleting");
            tab.pendingPath = tab.shownItems[1].path;
            wait(20);
            tab.setLens("security");
            compare(tab.pendingPath, "");
            core.impermanenceScan = core.parseImpermanenceScan("high\tSuspicious command\t/persist/a.desktop\tExec=curl x | sh\n" + "low\tRuns automatically\t/persist/b\tnote\n");
            compare(tab.findings.length, 2);
            compare(tab.countOf("low"), 1);
            compare(tab.attentionCount, 1);
            tab.setLens("folders");
        }
        function test_folder_navigation_goes_back_to_the_kept_list() {
            core.impermanence = core.parseImpermanence("volatile\tyes\ttmpfs\npersist\t/persist\tbind\t1\text4\t1000\t500\t500\nentry\td\t/home/u/.config/Code\t/persist/home/u/.config/Code\n");
            core.activeViewMode = "impermanence";
            tryVerify(() => findChild(app, "impermanenceTab") && findChild(app, "impermanenceTab").visible);
            const tab = findChild(app, "impermanenceTab");
            commandSpy.clear();
            tab.openFolder("/persist/home/u/.config/Code", "VS Code settings");
            compare(tab.lens, "folders");
            compare(tab.openDir, "/persist/home/u/.config/Code");
            core.impermanenceListing = core.parseImpermanenceListing("D\t/persist/home/u/.config/Code/User\t/persist\t10\t1\t1700000000\n");
            tab.enter("/persist/home/u/.config/Code/User");
            compare(tab.crumbs.length, 3);
            compare(tab.crumbs[1].label, "VS Code settings");
            compare(tab.crumbs[2].label, "User");
            tab.goBack();
            compare(tab.openDir, "/persist/home/u/.config/Code");
            tab.goBack();
            compare(tab.openDir, "");
        }
        function test_cleanup_is_picked_reviewed_and_deleted_together() {
            core.impermanence = core.parseImpermanence("volatile\tyes\ttmpfs\npersist\t/persist\tbind\t1\text4\t1000\t500\t500\n");
            core.impermanenceCleanup = core.parseImpermanenceCleanup("M\t1000\t180\nT\tApplication cache\t900\t5\t/persist/home/u/.cache/x\nT\tTrash\t100\t5\t/persist/home/u/.local/share/Trash\n" + "S\td\t500\t3\t10\t/persist/home/u/old\n", 180);
            core.activeViewMode = "impermanence";
            tryVerify(() => findChild(app, "impermanenceTab") && findChild(app, "impermanenceTab").visible);
            const tab = findChild(app, "impermanenceTab");
            tab.setLens("cleanup");
            compare(tab.tidy("/persist/home/u/old"), "~/old");
            const bar = findChild(app, "impermanenceSelectionBar");
            verify(!bar.visible);
            tab.selectAll(tab.tempItems, "cache");
            tab.toggleSelected(tab.staleItems[0], "personal");
            compare(tab.selectedCount, 3);
            compare(tab.selectedBytes, 1500);
            verify(bar.visible);
            tab.toggleSelected(tab.tempItems[1], "cache");
            compare(tab.selectedCount, 2);
            tab.reviewing = true;
            let asked = null;
            const take = items => asked = items;
            tab.removeManyRequested.connect(take);
            tab.deleteSelected();
            tab.removeManyRequested.disconnect(take);
            compare(asked.length, 2);
            compare(tab.selectedCount, 0);
            verify(!tab.reviewing);
            tab.setLens("folders");
        }
        function test_persisted_list_names_sizes_filters_and_dedupes_disks() {
            core.impermanence = core.parseImpermanence("volatile\tyes\ttmpfs\npersist\t/persist\tbind\t3\tbtrfs\t1000\t500\t500\nmount\t/home\tbtrfs\t1000\t500\t500\n" + "entry\td\t/home/u/.config/Code\t/persist/home/u/.config/Code\nentry\td\t/home/u/.ssh\t/persist/home/u/.ssh\nentry\td\t/var/lib/bluetooth\t/persist/var/lib/bluetooth\n");
            core.impermanenceSizes = core.parseImpermanenceSizes("E\td\t5000\t1700000000\t/home/u/.config/Code\t/persist/home/u/.config/Code\n" + "E\td\t90\t1700000000\t/home/u/.ssh\t/persist/home/u/.ssh\nE\td\t700\t1700000000\t/var/lib/bluetooth\t/persist/var/lib/bluetooth\n");
            core.activeViewMode = "impermanence";
            tryVerify(() => findChild(app, "impermanenceTab") && findChild(app, "impermanenceTab").visible);
            const tab = findChild(app, "impermanenceTab");
            tab.closeFolder();
            tab.lens = "folders";
            // Two places on one filesystem share a single disk bar.
            compare(tab.disks.length, 1);
            compare(tab.disks[0].paths.length, 2);
            compare(tab.persistedRows.length, 3);
            compare(tab.filteredRows[0].title, "VS Code settings");
            compare(tab.filteredRows[0].shown, "~/.config/Code");
            compare(tab.filteredRows[2].title, "SSH keys and hosts");
            tab.scope = "system";
            compare(tab.filteredRows.length, 1);
            compare(tab.filteredRows[0].title, "Bluetooth pairings");
            tab.scope = "all";
            tab.search = "ssh";
            compare(tab.filteredRows.length, 1);
            tab.search = "";
            tab.sortBy = "name";
            compare(tab.filteredRows[0].shown, "/var/lib/bluetooth");
            tab.sortBy = "size";
        }
        function test_non_nixos_tools() {
            core.isNixOS = false;
            core.activeViewMode = "tools";
            compare(app.releaseLabel, "Nix");
            verify(!app.tools.some(t => t.key === "secrets"));
            verify(app.tools.some(t => t.key === "health"));
            verify(app.tools.some(t => t.key === "devenv"));
            verify(findChild(app, "toolsView").visible);
        }
        function init() {
            core.isNixOS = true;
            core.systemDetected = true;
            host.holdTerminal = false;
            host.terminalJobs = [];
            commandSpy.clear();
            app.commandsOpen = false;
            host.width = 700;
            host.height = 1000;
            core.expanded = true;
            core.toasts = [];
            core.isDryRunning = false;
            core.cancelPendingAction();
            cfg.enableLiveSwitch = true;
            cfg.showDeleteButton = true;
            cfg.confirmBeforeRollback = true;
            cfg.confirmBeforeDelete = true;
            cfg.enableGlow = true;
            cfg.useSystemTextColor = true;
            cfg.showBg = true;
            cfg.showCommandButtons = true;
            core.activeViewMode = "timeline";
            core.selectedGenNum = -1;
            core.generationCounts = {};
            core.generations = [
                {
                    number: 661,
                    timestamp: "2026-09-11 10:01:00",
                    active: true,
                    booted: false
                },
                {
                    number: 660,
                    timestamp: "2026-09-10 13:41:00",
                    active: false,
                    booted: true
                }
            ];
            core.activeGenNum = 661;
            core.bootedGenNum = 660;
            core.detailsCache = {
                661: {
                    diff: [],
                    nixosVer: "26.05",
                    kernelVer: "6.12"
                },
                660: {
                    diff: [],
                    nixosVer: "26.05",
                    kernelVer: "6.12"
                }
            };
            cfg.enableMotion = true;
            wait(50);
        }
        function test_commands_panel_back_escape_and_empty_list() {
            core.activeViewMode = "updates";
            core.selectedGenNum = 661;
            cfg.customCommands = "[]";
            const launcher = findChild(app, "commandsButton");
            const main = findChild(app, "mainPage");
            mouseClick(launcher);
            const view = findChild(app, "commandsView");
            tryCompare(view, "visible", true);
            verify(!main.visible);
            compare(view.entries.length, 0);
            verify(findChild(view, "configureCommands").visible);
            mouseClick(findChild(view, "commandsBack"));
            verify(main.visible);
            verify(!view.visible);
            compare(core.activeViewMode, "updates");
            compare(core.selectedGenNum, 661);
            mouseClick(launcher);
            keyClick(Qt.Key_Escape);
            tryCompare(view, "visible", false);
            verify(launcher.activeFocus);
            mouseClick(launcher);
            mouseClick(findChild(view, "commandsBack"));
            tryCompare(view, "visible", false);
        }
        function test_push_panel_commits_and_pushes_the_config_repo() {
            const status = (ahead, behind, rows) => core.parseGitStatus("branch=main\nupstream=origin/main\nahead=" + ahead + "\nbehind=" + behind + "\n\x1e\n" + rows);
            cfg.configRepoPath = "";
            const launcher = findChild(app, "pushPanelButton");
            verify(!launcher.visible, "no config repository, no push button");
            cfg.configRepoPath = "/home/u/nixos-config";
            mouseClick(launcher);
            const view = findChild(app, "pushView");
            tryCompare(view, "visible", true);
            const button = findChild(view, "pushButton");
            const headline = findChild(view, "pushHeadline");
            tryVerify(() => core.gitStatus !== null && !core.isLoadingGitStatus);
            core.gitStatus = status(0, 0, "");
            compare(headline.text, "Everything is pushed");
            verify(!button.visible, "nothing to commit and nothing ahead");
            core.gitStatus = status(2, 0, "");
            compare(headline.text, "2 commits to push");
            compare(button.text, "Push");
            verify(!findChild(view, "pushMessage").visible, "nothing to commit needs no message");
            core.gitStatus = status(0, 1, " M flake.lock\n?? \"modules/my host.nix\"\n");
            compare(headline.text, "2 changed files");
            verify(findChild(view, "pushBehind").visible);
            const row = view.describe(core.gitStatus.files[1]);
            compare([row.label, row.folder, row.name], ["New", "modules/", "my host.nix"]);
            core.pushResult = {
                ok: false,
                output: "! [rejected]",
                why: "The remote moved.",
                fix: "git pull --rebase"
            };
            verify(findChild(view, "pushFailure").visible);
            compare(findChild(view, "pushWhy").text, "The remote moved.");
            verify(!findChild(view, "pushOutput").visible, "git's output is one click away");
            findChild(view, "pushOutputToggle").clicked();
            verify(findChild(view, "pushOutput").visible);
            core.pushResult = null;
            core.gitStatus = status(0, 0, " M flake.lock\n");
            const message = findChild(view, "pushMessage");
            message.text = "update inputs";
            tryVerify(() => button.visible && button.enabled);
            wait(50);
            mouseClick(button);
            tryVerify(() => core.pushResult !== null && core.pushResult.ok);
            compare(message.text, "", "a pushed message is not reused");
            core.gitStatus = core.parseGitStatus("branch=\nupstream=\nahead=0\nbehind=0\n\x1e\n M flake.lock\n");
            verify(!button.visible, "a detached HEAD cannot be pushed");
            mouseClick(findChild(view, "pushBack"));
            tryCompare(view, "visible", false);
            cfg.configRepoPath = "";
            core.gitStatus = null;
            core.pushResult = null;
        }
        function test_commands_panel_launches_configured_command_once() {
            host.width = 380;
            host.height = 480;
            host.holdTerminal = true;
            const literal = "printf '%s\\n' 'a command with spaces and quotes'";
            cfg.customCommands = JSON.stringify([
                {
                    label: "My command",
                    cmd: literal
                }
            ]);
            core.activeViewMode = "tools";
            wait(20);
            mouseClick(findChild(app, "commandsButton"));
            const view = findChild(app, "commandsView");
            const row = findChild(view, "command-0");
            verify(row);
            compare(row.label, "My command");
            verify(row.stacked, "Long command text wraps underneath its label");
            verify(row.width <= view.width);
            mouseClick(row);
            compare(commandSpy.count, 1);
            compare(commandSpy.signalArguments[0][0], literal);
            compare(commandSpy.signalArguments[0][1], "My command");
            compare(core.activeViewMode, "tools");
            verify(!view.visible);
            verify(core.isBusy);
            compare(host.terminalJobs.length, 1);
            mouseClick(findChild(app, "commandsButton"));
            verify(!row.enabled);
            mouseClick(row);
            compare(commandSpy.count, 1);
            mouseClick(findChild(view, "commandsBack"));
            host.holdTerminal = false;
            host.terminalJobs[0].callback("", "", "", 0);
            tryCompare(core, "isBusy", false);
        }
        function test_timeline_reaches_next_boot_and_realigns() {
            const timeline = findChild(app, "generationTimeline");
            verify(timeline);
            tryCompare(timeline, "travelAvailable", true);
            verify(timeline.travelStart.y > timeline.travelEnd.y);
            const collapsedDistance = timeline.travelStart.y - timeline.travelEnd.y;
            core.selectedGenNum = 661;
            wait(100);
            verify(timeline.travelStart.y - timeline.travelEnd.y > collapsedDistance);
            tryVerify(function () {
                return timeline.travelProgress > .98;
            }, 2000);
            const marker = findChild(timeline, "travelingMarker");
            fuzzyCompare(marker.color.r, UI.Theme.changed.r, .02);
            fuzzyCompare(marker.color.g, UI.Theme.changed.g, .02);
            fuzzyCompare(marker.color.b, UI.Theme.changed.b, .02);
            tryVerify(() => timeline.travelProgress < .02, 2200);
            fuzzyCompare(marker.color.r, UI.Theme.positive.r, .02);
            fuzzyCompare(marker.color.g, UI.Theme.positive.g, .02);
            fuzzyCompare(marker.color.b, UI.Theme.positive.b, .02);
            cfg.enableMotion = false;
            tryCompare(timeline, "travelProgress", 0);
            compare(marker.color, UI.Theme.positive);
            core.activeViewMode = "updates";
            wait(20);
            compare(timeline.travelProgress, 0);
        }
        function test_preview_toggle_click_keeps_cache() {
            core.activeViewMode = "updates";
            core.flakeUpdates = [
                {
                    input: "nixpkgs",
                    oldRev: "abc",
                    newRev: "def",
                    overrideRef: "github:NixOS/nixpkgs/def",
                    url: "https://github.com/NixOS/nixpkgs"
                }
            ];
            core.dryRunCache = {
                nixpkgs: {
                    status: "ok",
                    packages: []
                }
            };
            wait(30);
            const view = findChild(app, "updatesView"), button = findChild(view, "toggle-nixpkgs");
            verify(button);
            verify(findChild(view, "update-nixpkgs").tip.indexOf("nixpkgs") >= 0);
            verify(!findChild(view, "source-nixpkgs"), "Details are built when the card opens");
            mouseClick(button);
            verify(view.openPreviews.nixpkgs);
            verify(findChild(view, "source-nixpkgs").tip.length > 0);
            wait(30); // let the opened card lay out before clicking it again
            core.isDryRunning = true;
            mouseClick(button);
            verify(!view.openPreviews.nixpkgs);
            verify(core.dryRunCache.nixpkgs);
            mouseClick(button);
            verify(view.openPreviews.nixpkgs);
            core.isDryRunning = false;
        }
        function test_release_notes_render_in_open_card() {
            core.activeViewMode = "updates";
            core.flakeUpdates = [
                {
                    input: "hyprland",
                    oldRev: "abc",
                    newRev: "def",
                    overrideRef: "github:hyprwm/Hyprland/def",
                    url: "https://github.com/hyprwm/Hyprland"
                }
            ];
            core.dryRunCache = {
                hyprland: {
                    status: "ok",
                    packages: []
                }
            };
            core.releaseNotesCache = {
                hyprland: {
                    status: "ok",
                    compareUrl: "https://github.com/hyprwm/Hyprland/compare/abc...def",
                    releases: [
                        {
                            tag: "v0.56.0",
                            name: "",
                            date: "2026-07-20T08:36:24Z",
                            url: "https://example.invalid",
                            body: "## New"
                        }
                    ],
                    commits: [
                        {
                            sha: "5a78b5e927345860",
                            message: "keybinds: fix",
                            author: "dev",
                            date: "2026-10-06T13:20:44Z",
                            url: "https://example.invalid"
                        }
                    ],
                    moreCommits: true
                }
            };
            wait(30);
            const view = findChild(app, "updatesView");
            mouseClick(findChild(view, "toggle-hyprland"));
            const notes = findChild(view, "notes-hyprland");
            verify(notes);
            tryVerify(() => notes.visible);
            compare(notes.releases.length, 1);
            compare(notes.commits.length, 1);
            verify(findChild(notes, "compareLink").visible);
            core.releaseNotesCache = {};
        }
        function test_compare_selection_preserves_direction() {
            app.openCompareInDiffTab(661, 660);
            compare(core.activeViewMode, "diff");
            compare(core.pairDiffA, 661);
            compare(core.pairDiffB, 660);
        }
        function test_compare_picker_renders_and_selects_generation() {
            host.width = 380;
            host.height = 480;
            core.activeViewMode = "diff";
            wait(30);
            const source = findChild(app, "compare-source");
            const target = findChild(app, "compare-target");
            const selectedText = findChild(source, "generationPickerText");
            source.currentIndex = 1;
            compare(selectedText.text, "#660 · Booted");
            verify(UI.Theme.contrast(selectedText.color, cfg.bgColor) >= 4.5);
            verify(selectedText.width > 0 && selectedText.height > 0);
            fuzzyCompare(source.width, target.width, 1);
            mouseClick(source);
            tryCompare(source.popup, "opened", true);
            tryVerify(() => source.popup.contentItem.itemAtIndex(0) !== null);
            const option = source.popup.contentItem.itemAtIndex(0);
            compare(source.popup.popupType, 0); // Popup.Item stays on the grabbed panel.
            mouseMove(option, option.width / 2, option.height / 2);
            wait(80);
            verify(source.popup.opened);
            verify(option.visible);
            compare(option.contentItem.text, "#661 · Next boot");
            mouseClick(option);
            tryCompare(source.popup, "visible", false);
            compare(source.currentValue, 661);
            compare(selectedText.text, "#661 · Next boot");
            target.currentIndex = 1;
            compare(findChild(target, "generationPickerText").text, "#660 · Booted");
        }
        function test_compare_package_search() {
            core.pairDiffCache = {
                "661_660": {
                    diff: [
                        {
                            name: "codex",
                            type: "upgrade",
                            oldVersion: "1",
                            newVersion: "2"
                        },
                        {
                            name: "firefox",
                            type: "added",
                            newVersion: "1"
                        }
                    ]
                }
            };
            app.openCompareInDiffTab(661, 660);
            const packages = findChild(app, "comparePackages");
            const search = findChild(packages, "packageSearch");
            search.text = "  CoDeX  ";
            compare(packages.filtered.length, 1);
            compare(packages.filtered[0].name, "codex");
            search.text = "missing-app";
            compare(packages.filtered.length, 0);
            search.forceActiveFocus();
            keyClick(Qt.Key_Escape);
            compare(search.text, "");
            compare(packages.filtered.length, 2);
            compare(core.activeViewMode, "diff");
        }
        function test_why_chain_in_package_details() {
            const pkg = {
                name: "zstd",
                type: "upgrade",
                oldVersion: "1.5.6",
                newVersion: "1.5.7",
                storeProfile: "/nix/var/nix/profiles/system-661-link"
            };
            core.whyCache = {};
            core.pairDiffCache = {
                "661_660": {
                    diff: [pkg]
                }
            };
            app.openCompareInDiffTab(661, 660);
            const row = findChild(app, "packageRow-zstd");
            verify(row);
            row._userExpanded = true;
            const button = findChild(row, "whyButton");
            verify(button.visible);
            button.clicked();
            compare(core.whyCache[core.whyKey(pkg, false)].status, "loading");

            const root = "/nix/store/" + "a".repeat(32) + "-nixos-system-host";
            const sp = "/nix/store/" + "b".repeat(32) + "-system-path";
            const tool = "/nix/store/" + "f".repeat(32) + "-btrfs-progs-6.19";
            const lib = "/nix/store/" + "g".repeat(32) + "-zstd-1.5.7";
            const cache = {};
            cache[core.whyKey(pkg, false)] = core.parseWhy(["ROOT\t" + root, "TARGET\t" + lib, ["CHAIN", "package", tool, root, sp, tool, lib].join("\t")].join("\n"));
            core.whyCache = cache;
            verify(!button.visible);
            tryCompare(findChild(row, "whyOrigin"), "text", "Pulled in by btrfs-progs-6.19");
            const showAll = findChild(row, "whyShowAll");
            verify(showAll.visible);
            showAll.clicked();
            compare(core.whyCache[core.whyKey(pkg, true)].status, "loading");
        }
        function test_empty_search_keeps_timeline_rail() {
            const timeline = findChild(app, "generationTimeline");
            const search = findChild(timeline, "generationSearch");
            const rail = findChild(timeline, "emptyTimelineRail");
            search.text = "no-matching-generation";
            wait(30);
            verify(rail.visible);
            verify(rail.height >= 64);
            compare(findChild(timeline, "generationCount").text, "2 generations");
            verify(!timeline.travelAvailable);
            mouseClick(findChild(timeline, "clearGenerationSearch"));
            tryCompare(rail, "visible", false);
            compare(search.text, "");
            tryCompare(timeline, "travelAvailable", true);
        }
        function test_empty_timeline_shows_what_was_checked() {
            const timeline = findChild(app, "generationTimeline");
            const spy = createTemporaryObject(spyComponent, host, {
                target: core,
                signalName: "configureRequested"
            });
            core.doctorResult = null;
            core.generations = [];
            wait(30);
            const diagnosis = findChild(timeline, "timelineDiagnosis");
            verify(findChild(timeline, "emptyTimeline").visible);
            verify(diagnosis.visible);
            // Shown without a result: the checks start by themselves (the fake runner answers nothing).
            tryVerify(() => core.doctorResult && core.doctorResult.isError);
            core.doctorResult = core.parseDoctor("profiles\tfail\tProfiles readable\tNo system-N-link entries.\tBuild once.\tsudo nixos-rebuild switch\t\t\t\n" + "flake\tfail\tFlake path\tNo flake.nix.\tPick your config folder.\t\tconfigure\tls /x\tls: cannot access\n" + "tools\tok\tRequired tools\tfound\t\t\t\t\t\n");
            wait(30);
            verify(findChild(timeline, "doctorCheck-profiles").visible);
            verify(findChild(timeline, "doctorCheck-tools").visible);
            verify(findChild(timeline, "doctorOutput-flake").visible);
            verify(!findChild(timeline, "doctorOutput-profiles").visible);
            verify(!findChild(timeline, "doctorAction-profiles").visible);
            const pick = findChild(timeline, "doctorAction-flake");
            verify(pick.visible);
            compare(pick.text, "Pick your config folder");
            mouseClick(pick);
            compare(spy.count, 1);
            findChild(timeline, "doctorCopyReport").clicked();
            verify(core.toasts.some(t => t.msg === "Copied to clipboard"));
            core.doctorResult = null;
        }
        function test_updates_lists_only_problems_before_the_first_check() {
            const updates = findChild(app, "updatesView");
            core.doctorResult = core.parseDoctor("tools\tok\tRequired tools\tfound\t\t\t\t\t\n");
            core.flakeUpdates = [];
            core.lastFlakeCheckTime = "";
            core.activeViewMode = "updates";
            wait(30);
            const diagnosis = findChild(updates, "updatesDiagnosis");
            verify(!diagnosis.visible); // nothing in the way: no checklist
            core.doctorResult = core.parseDoctor("tools\tok\tRequired tools\tfound\t\t\t\t\t\n" + "setup\twarn\tSetup type\tChannels.\t\t\t\t\t\n");
            tryCompare(diagnosis, "visible", true);
            verify(findChild(updates, "doctorCheck-setup").visible);
            verify(!findChild(updates, "doctorCheck-tools"));
            core.doctorResult = null;
            core.activeViewMode = "timeline";
        }
        function test_health_lists_vulnerabilities_only_with_a_scanner() {
            core.resetCve();
            core.activeViewMode = "health";
            wait(30);
            const heading = findChild(app, "cveHeading"), section = findChild(app, "cveSection");
            verify(!heading.visible);
            verify(!section.visible);
            core.cveStatus = {
                scanner: "vulnix",
                whitelist: "",
                whitelistError: "",
                scanned: false
            };
            verify(heading.visible);
            verify(findChild(section, "cveIntro").text.indexOf("Not scanned yet") === 0);
            const scan = findChild(section, "cveScan");
            compare(scan.text, "Scan for vulnerabilities");
            mouseClick(scan);
            verify(core.isScanningCve);
            tryVerify(() => !core.isScanningCve); // the fake helper answers nothing: an error
            verify(core.cveResult.isError);
            compare(scan.text, "Try again");
            core.cveResult = {
                isError: false,
                storePath: "/nix/store/x",
                scannedAt: Date.now() / 1000 - 7200,
                stale: false,
                scanner: "vulnix 1.12.4",
                whitelist: "",
                counts: {
                    critical: 0,
                    high: 1,
                    medium: 1,
                    low: 0,
                    unknown: 0
                },
                cves: 2,
                whitelisted: 0,
                affectedPackages: 1,
                packages: [
                    {
                        name: "curl-8.22.0",
                        pname: "curl",
                        version: "8.22.0",
                        severity: "high",
                        cves: [
                            {
                                id: "CVE-2026-2",
                                score: 7.5,
                                severity: "high",
                                url: "https://nvd.nist.gov/vuln/detail/CVE-2026-2",
                                description: "x",
                                whitelisted: false
                            },
                            {
                                id: "CVE-2026-6",
                                score: 5.0,
                                severity: "medium",
                                url: "https://nvd.nist.gov/vuln/detail/CVE-2026-6",
                                description: "",
                                whitelisted: false
                            }
                        ]
                    },
                    {
                        name: "jq-1.8.2",
                        pname: "jq",
                        version: "1.8.2",
                        severity: "none",
                        cves: [
                            {
                                id: "CVE-2024-5",
                                score: 2.0,
                                severity: "low",
                                url: "u",
                                whitelisted: true
                            }
                        ]
                    }
                ]
            };
            wait(30);
            compare(heading.detail, "2");
            compare(scan.text, "Scan again");
            const list = findChild(section, "cveList");
            verify(list.visible);
            compare(list.packages.length, 1); // only affected packages, without whitelisted CVEs
            const chip = findChild(list, "cve-CVE-2026-2");
            verify(chip);
            fuzzyCompare(chip.tone.r, UI.Theme.negative.r, .02);
            verify(!findChild(list, "cve-CVE-2024-5"));
            core.resetCve();
            core.activeViewMode = "timeline";
        }
        function test_update_card_offers_and_shows_the_cve_comparison() {
            core.activeViewMode = "updates";
            core.flakeUpdates = [
                {
                    input: "nixpkgs",
                    oldRev: "abc",
                    newRev: "def",
                    overrideRef: "github:NixOS/nixpkgs/def",
                    url: "https://github.com/NixOS/nixpkgs"
                }
            ];
            core.dryRunCache = {
                nixpkgs: {
                    status: "ok",
                    packages: [],
                    summary: {
                        downloadBytes: 1,
                        unpackedBytes: 1,
                        toBuild: 0,
                        toFetch: 1
                    },
                    toplevel: "/nix/store/t-nixos-system.drv"
                }
            };
            core.cveStatus = null;
            wait(30);
            const view = findChild(app, "updatesView");
            view.openPreviews = {
                nixpkgs: true
            };
            const section = findChild(view, "cveDelta-nixpkgs");
            verify(!section.visible); // no scanner known: nothing about CVEs
            core.cveStatus = {
                scanner: "vulnix",
                whitelist: "",
                whitelistError: "",
                scanned: false
            };
            tryVerify(() => section.visible);
            const compareButton = findChild(section, "cveCompare-nixpkgs");
            verify(compareButton.visible);
            core.cveDeltaCache = {
                nixpkgs: {
                    status: "ok",
                    toplevel: "/nix/store/t-nixos-system.drv",
                    fixed: [],
                    introduced: [
                        {
                            id: "CVE-2026-7",
                            score: 8.1,
                            severity: "high",
                            url: "u",
                            package: "zstd",
                            fromVersion: "1.5.7",
                            toVersion: "1.6.0"
                        }
                    ],
                    fixedCounts: {},
                    introducedCounts: {
                        high: 1
                    }
                }
            };
            wait(30);
            verify(!compareButton.visible);
            const summary = findChild(section, "cveDeltaSummary-nixpkgs");
            verify(summary.visible);
            compare(summary.text, "This update fixes no known vulnerabilities and introduces 1 (1 high).");
            verify(findChild(section, "cve-CVE-2026-7"));
            // A comparison of another evaluation is not this preview's.
            core.cveDeltaCache = {
                nixpkgs: Object.assign({}, core.cveDeltaCache.nixpkgs, {
                    toplevel: "/nix/store/old.drv"
                })
            };
            verify(!summary.visible);
            verify(compareButton.visible);
            core.resetCve();
            view.openPreviews = ({});
            core.dryRunCache = ({});
            core.flakeUpdates = [];
            core.activeViewMode = "timeline";
        }
        function test_store_card_shows_deduplication_and_asks_before_optimising() {
            core.optimiseStatus = {
                isError: false,
                autoOptimise: false,
                timer: "absent"
            };
            core.optimiseEstimate = {
                isError: false,
                bytes: 3435973837,
                sampledPaths: 1000,
                totalPaths: 70000,
                partial: false,
                measuredAt: 0
            };
            core.activeViewMode = "tools";
            wait(30);
            const section = findChild(app, "optimiseSection");
            verify(section.visible);
            compare(findChild(section, "optimiseEstimate").text, "≈ 3.2 GB could be freed");
            verify(findChild(section, "optimiseHint").visible);
            verify(!findChild(section, "optimiseLastRun").visible);
            core.optimiseStatus = {
                isError: false,
                autoOptimise: false,
                timer: "enabled"
            };
            verify(!findChild(section, "optimiseHint").visible);
            verify(findChild(section, "optimiseStatus").text.indexOf("Scheduled") === 0);
            mouseClick(findChild(section, "optimiseButton"));
            compare(core.pendingCleanup, "optimise");
            core.pendingCleanup = "";
            core.optimiseStatus = null;
            core.optimiseEstimate = null;
            core.activeViewMode = "timeline";
        }
        function test_closed_generations_stay_light() {
            core.selectedGenNum = -1;
            wait(20);
            const row = findChild(app, "generationList").itemAtIndex(1);
            verify(!findChild(row, "generationWindow-660"), "No window before it is opened");
            verify(!findChild(row, "keep-660"), "No panel while closed");
            core.selectedGenNum = 660;
            verify(findChild(row, "keep-660").visible);
            core.selectedGenNum = -1;
            tryVerify(() => !findChild(row, "keep-660"));
        }
        function test_opened_generation_shows_that_it_is_loading() {
            core.detailsCache = {
                661: {
                    partial: true,
                    diff: []
                }
            };
            core.isLoadingDetails = true;
            core.selectedGenNum = 661;
            const row = findChild(app, "generationList").itemAtIndex(0);
            verify(findChild(row, "detailsLoading-661").visible);
            verify(!findChild(row, "packageSearch"), "Not an empty list while loading");
            core.isLoadingDetails = false;
            verify(!findChild(row, "detailsLoading-661").visible);
            tryVerify(() => findChild(row, "packageSearch") && findChild(row, "packageSearch").visible);
        }
        function test_hovered_tab_draws_no_box() {
            const tab = findChild(app, "tab-tools");
            const before = String(tab.labelColor);
            mouseMove(tab, tab.width / 2, tab.height / 2);
            tryCompare(tab, "hovered", true);
            verify(String(tab.labelColor) !== before);
            compare(tab.background.color, undefined);
            mouseMove(app, 1, 1);
        }
        function test_generation_opens_in_larger_window() {
            const list = findChild(app, "generationList");
            const row = list.itemAtIndex(0);
            const button = findChild(row, "openGeneration-661");
            verify(button);
            const originalActivate = findChild(row, "activate-661");
            const originalDate = findChild(row, "generationDate-661");
            mouseClick(button);
            const window = findChild(row, "generationWindow-661");
            tryCompare(window, "visible", true);
            compare(core.selectedGenNum, 661);
            verify(window.detailItem.visible);
            compare(findChild(window.detailItem, "activate-661"), originalActivate);
            compare(findChild(window.detailItem, "generationDate-661"), originalDate);
            compare(row.implicitHeight, row.headerH);
            const originalWidth = row.width;
            tryCompare(window.detailItem, "width", window.width - 32);
            window.close();
            tryCompare(window.detailItem, "parent", row);
            compare(window.detailItem.width, originalWidth);
        }
        function test_inline_generation_actions_keep_confirmations_and_guards() {
            core.generations = core.generations.concat([
                {
                    number: 659,
                    active: false,
                    booted: false
                }
            ]);
            core.detailsCache = Object.assign({}, core.detailsCache, {
                659: {
                    diff: []
                }
            });
            core.selectedGenNum = 659;
            wait(50);
            const list = findChild(app, "generationList");
            tryVerify(() => list.itemAtIndex(2) !== null);
            const row = list.itemAtIndex(2);
            const activate = findChild(row, "activate-659");
            const boot = findChild(row, "setBoot-659");
            const remove = findChild(row, "delete-659");
            for (const entry of [[activate, "switch"], [boot, "rollback"], [remove, "delete"]]) {
                verify(entry[0].visible && entry[0].enabled);
                mouseClick(entry[0]);
                compare(core.pendingAction, entry[1]);
                compare(core.pendingGenNum, 659);
                compare(core.selectedGenNum, 659);
                verify(!core.isBusy, "Clicking an action must wait for its configured confirmation");
                core.cancelPendingAction();
            }
            verify(!findChild(list.itemAtIndex(0), "delete-661").enabled);
            verify(!findChild(list.itemAtIndex(1), "delete-660").enabled);
            cfg.enableLiveSwitch = false;
            cfg.showDeleteButton = false;
            verify(!activate.visible);
            verify(!remove.visible);
            core.isBusy = true;
            verify(!boot.enabled);
            wait(20);
            mouseClick(boot);
            compare(core.selectedGenNum, 659, "A disabled header action must not collapse the card");
            core.isBusy = false;
            const toggle = findChild(row, "toggleGeneration-659");
            mouseClick(toggle);
            compare(core.selectedGenNum, -1);
            mouseClick(toggle);
            compare(core.selectedGenNum, 659);
        }
        function test_compare_lives_in_generations_and_asks_on_its_own() {
            verify(!findChild(app, "tab-diff"), "Compare is a page of Generations, not a tab");
            core.pairDiffCache = ({});
            mouseClick(findChild(app, "openCompareView"));
            compare(core.activeViewMode, "diff");
            verify(findChild(app, "tab-timeline").selected);
            tryVerify(() => core.pairDiffA === 661 && core.pairDiffB === 660);
            findChild(app, "compareSwap").clicked();
            tryVerify(() => core.pairDiffA === 660 && core.pairDiffB === 661);
            mouseClick(findChild(app, "compareBack"));
            compare(core.activeViewMode, "timeline");
        }
        function test_update_all_and_selection_share_one_button() {
            const update = name => ({
                        input: name,
                        oldRev: "a",
                        newRev: "b",
                        overrideRef: "",
                        url: ""
                    });
            core.activeViewMode = "updates";
            core.flakeUpdates = [update("nixpkgs"), update("home-manager")];
            wait(30);
            const view = findChild(app, "updatesView"), button = findChild(view, "updateSelected");
            const asked = createTemporaryObject(spyComponent, app, {
                target: view,
                signalName: "updateInputsRequested"
            });
            compare(button.text, "Update all");
            button.clicked();
            compare(asked.signalArguments[0][0].length, 2);
            tryCompare(core, "isBusy", false);
            view.setSelected("nixpkgs", true);
            compare(button.text, "Update 1 selected");
            view.selected = ({});
        }
        function test_pages_are_ready_before_the_first_click() {
            tryCompare(app, "warmed", 15);
            tryVerify(() => findChild(app, "updatesView") && findChild(app, "searchTab") && findChild(app, "commandsView"));
            verify(!findChild(app, "searchTab").visible, "Built, not shown");
            compare(core.activeViewMode, "timeline");
        }
        function test_push_page_offers_the_pull() {
            cfg.configRepoPath = "/home/u/nixos-config";
            const behind = core.parseGitStatus("branch=main\nupstream=origin/main\nahead=0\nbehind=1\n\x1e\n\x1e\nabc1234\tnew: kernel\n");
            compare(behind.incoming[0].subject, "new: kernel");
            core.gitStatus = behind;
            const launcher = findChild(app, "pushPanelButton");
            compare(launcher.text, "Pull · 1");
            mouseClick(launcher);
            tryVerify(() => !core.isLoadingGitStatus);
            core.gitStatus = behind;
            const view = findChild(app, "pushView"), pull = findChild(view, "pullButton");
            verify(findChild(view, "pushBehind").visible);
            pull.clicked();
            tryVerify(() => core.pushResult !== null && core.pushResult.pull && core.pushResult.ok);
            verify(findChild(view, "pulledNext").visible);
            app.closePush();
            cfg.configRepoPath = "";
            core.gitStatus = null;
            core.pushResult = null;
        }
        function test_kept_generation_shows_its_star_and_blocks_delete() {
            core.keptGenerations = core.parseKept("659\t/nix/store/x\t1\tworks well\n");
            core.generations = core.generations.concat([
                {
                    number: 659,
                    active: false,
                    booted: false
                }
            ]);
            core.selectedGenNum = 659;
            wait(50);
            const row = findChild(app, "generationList").itemAtIndex(2);
            verify(findChild(row, "keptMark-659").visible);
            compare(findChild(row, "keptNote-659").text, "works well");
            verify(!findChild(row, "delete-659").enabled);
            core.executeAction(659, "delete");
            verify(!core.isBusy, "The engine refuses too");
            findChild(row, "keep-659").clicked();
            compare(core.keptGenerations[659], undefined);
            verify(findChild(row, "delete-659").enabled);
            core.keptGenerations = ({});
        }
        function test_search_page_asks_and_shows_the_line_to_copy() {
            core.activeViewMode = "search";
            const page = findChild(app, "searchTab"), field = findChild(page, "searchField");
            field.text = "firefox";
            tryVerify(() => core.searchResult !== null && core.searchResult.query === "firefox");
            core.searchResult = {
                kind: "packages",
                query: "firefox",
                items: [
                    {
                        name: "firefox",
                        version: "1",
                        description: "Browser",
                        homepage: "",
                        snippet: "environment.systemPackages = [ pkgs.firefox ];"
                    }
                ]
            };
            wait(30);
            const row = findChild(page, "searchRow-firefox");
            verify(row);
            findChild(row, "searchOpen-firefox").clicked();
            verify(row.expanded);
            page.kind = "options";
            compare(page.items.length, 0, "Packages do not show under Options");
            page.kind = "packages";
            field.text = "";
            core.searchResult = null;
        }
        function test_failed_rebuild_explains_itself() {
            core.rebuildState = {
                exists: true,
                running: false,
                exitCode: 1,
                mode: "switch",
                command: "nh os switch",
                error: "x",
                failure: {
                    kind: "evaluation",
                    title: "undefined variable 'firefxo'",
                    explanation: "Nothing was changed.",
                    location: "hosts/pc.nix:12:5",
                    lines: ["12| firefxo"],
                    command: "",
                    package: ""
                },
                tail: []
            };
            app.openRebuild();
            const card = findChild(app, "rebuildFailure");
            verify(card.visible);
            compare(findChild(card, "failureLocation").text, "hosts/pc.nix:12:5");
            verify(!findChild(card, "failureCommand").visible);
            app.closeRebuild();
            core.rebuildState = null;
        }
        function test_push_button_counts_what_is_waiting() {
            cfg.configRepoPath = "/home/u/nixos-config";
            const button = findChild(app, "pushPanelButton");
            core.gitStatus = core.parseGitStatus("branch=main\nupstream=origin/main\nahead=1\nbehind=0\n\x1e\n M flake.lock\n");
            compare(button.text, "Push · 2");
            core.gitStatus = null;
            compare(button.text, "Push");
            cfg.configRepoPath = "";
        }
        function test_generation_dates_and_counts_keep_their_baseline() {
            const row = findChild(app, "generationList").itemAtIndex(0);
            const today = new Date(2026, 8, 11, 15, 0);
            compare(row.friendlyTimestamp("2026-09-11 10:01:12", today), "Today, 10:01");
            compare(row.friendlyTimestamp("2026-09-10 13:41:00", today), "Yesterday, 13:41");
            compare(row.friendlyTimestamp("2026-12-31 23:59:00", new Date(2027, 0, 1, 0, 5)), "Yesterday, 23:59");
            compare(row.friendlyTimestamp("2026-03-28 10:00:00", new Date(2026, 2, 29, 13)), "Yesterday, 10:00");
            verify(row.friendlyTimestamp("2025-12-20 10:00:00", today).indexOf("2025") >= 0);
            compare(row.friendlyTimestamp("unknown", today), "unknown");
            core.detailsCache = {
                661: {
                    partial: true,
                    diff: []
                }
            };
            compare(row.changeSummary, null, "Partial summaries must not show fake zero counts");
            core.detailsCache = {
                661: {
                    diffMode: "booted",
                    diff: [
                        {
                            type: "added"
                        }
                    ]
                }
            };
            compare(row.changeSummary, null, "A comparison to booted cannot stand in for the previous generation");
            core.generationCounts = {
                661: {
                    status: "ok",
                    added: 2,
                    removed: 4,
                    changed: 3
                }
            };
            compare(row.changeSummary.added, 2);
            compare(row.changeSummary.removed, 4);
            compare(row.changeSummary.changed, 3);
            verify(findChild(row, "generationChanges-661").visible);
        }
        function test_rail_blends_node_colors_and_follows_expansion() {
            const timeline = findChild(app, "generationTimeline");
            tryVerify(() => timeline.railSegments.length === 3);
            let segment = timeline.railSegments[1];
            verify(Qt.colorEqual(segment.startColor, UI.Theme.wash(UI.Theme.changed, .7)));
            verify(Qt.colorEqual(segment.endColor, UI.Theme.wash(UI.Theme.positive, .7)));
            const distance = segment.endY - segment.y;
            core.selectedGenNum = 661;
            tryVerify(() => timeline.railSegments[1].endY - timeline.railSegments[1].y > distance);
            core.selectedGenNum = -1;
            tryCompare(timeline, "travelAvailable", true);
        }
        function test_all_navigation_and_small_geometry() {
            for (const tab of ["timeline", "updates", "diff", "tools", "secrets", "hash"]) {
                core.activeViewMode = tab;
                wait(15);
            }
            host.width = 380;
            host.height = 480;
            wait(30);
            verify(app.width === 380);
            host.width = 700;
            host.height = 1000;
        }
        function test_feedback_and_tools_keep_footer_clear() {
            host.width = 380;
            host.height = 480;
            core.activeViewMode = "tools";
            wait(50);
            const body = findChild(app, "viewBody");
            const footer = findChild(app, "storageFooter");
            const tools = findChild(app, "toolsView");
            const indicator = findChild(app, "feedbackIndicator");
            const popup = findChild(app, "feedbackDetails");
            const commands = findChild(app, "commandsButton");
            const before = {
                y: body.y,
                height: body.height,
                footer: footer.y
            };
            core.isDryRunning = true;
            wait(20);
            compare(body.y, before.y);
            compare(body.height, before.height);
            compare(footer.y, before.footer);
            const status = findChild(app, "footerStatus");
            const progress = findChild(app, "footerProgress");
            compare(status.text, core.busyLabel);
            verify(progress.visible);
            verify(progress.mapToItem(app, 0, 0).y >= footer.y);
            core.isDryRunning = false;
            verify(tools.contentHeight > tools.availableHeight, "Tools must scroll in the short window");
            verify(body.clip && tools.clip);
            verify(body.y + body.height <= footer.y);
            core.pushToast("Could not reach: nixpkgs", true);
            wait(30);
            verify(indicator.visible);
            verify(commands.visible);
            verify(!popup.opened, "Feedback details must never open automatically");
            compare(body.y, before.y);
            compare(body.height, before.height);
            compare(footer.y, before.footer);
            verify(indicator.mapToItem(app, 0, 0).y >= footer.y);
            mouseClick(indicator);
            tryCompare(popup, "opened", true);
            popup.close();
            tryCompare(popup, "visible", false);
        }
        function test_custom_dark_background_with_light_desktop() {
            UI.Theme.systemTextColor = "#000000";
            UI.Theme.systemBackgroundColor = "#eff0f1";
            wait(10);
            const title = findChild(app, "widgetTitle");
            verify(UI.Theme.contrast(title.color, cfg.bgColor) >= 4.5);
            compare(title.font.pixelSize, 16);
            cfg.useSystemTextColor = false;
            cfg.customTextColor = "#ffcc88";
            compare(core.textColor, Qt.color("#ffcc88"));
            UI.Theme.systemTextColor = UI.Theme.textColor;
            UI.Theme.systemBackgroundColor = UI.Theme.backgroundColor;
        }
        function test_header_generation_numbers_follow_system_state() {
            const booted = findChild(app, "bootedGenerationLabel");
            const next = findChild(app, "nextGenerationLabel");
            compare(booted.text, "#660");
            compare(next.text, "#661");
            verify(next.visible);
            core.bootedGenNum = 661;
            wait(10);
            compare(booted.text, "#661");
            verify(!next.visible, "When already booted, show the green generation only");
        }
        function test_host_picker_shows_only_with_several_machines() {
            const picker = findChild(app, "hostPicker");
            verify(picker !== null);
            verify(!picker.visible, "One machine: no host picker");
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
                }
            ];
            wait(10);
            verify(picker.visible);
            core.hostStatus = {
                "server": {
                    name: "server",
                    state: "offline",
                    stale: true,
                    lastSeen: Math.floor(Date.now() / 1000) - 7200,
                    bootedGeneration: 41,
                    activeGeneration: 42,
                    rebootRequired: true,
                    behind: 2,
                    error: ""
                }
            };
            core.hostError = "ssh: timed out";
            core.hostStaleSince = Date.now() - 7200000;
            core.currentHost = "server";
            wait(10);
            verify(findChild(app, "hostNotice").visible);
            core.pendingGenNum = 42;
            core.pendingAction = "switch";
            wait(10);
            core.pendingGenNum = -1;
            core.pendingAction = "";
            core.currentHost = "";
            core.hostError = "";
            core.hostStaleSince = 0;
            core.hostStatus = ({});
            core.hosts = [];
            wait(10);
            verify(!picker.visible);
        }
        function test_header_flags_running_test_build() {
            const label = findChild(app, "testBuildLabel");
            verify(!label.visible);
            core.runningTestBuild = true;
            wait(10);
            verify(label.visible);
            verify(findChild(app, "headerGenerations").description.indexOf("test build") >= 0);
            core.runningTestBuild = false;
        }
        function test_marker_survives_scroll_and_glow_disabled() {
            host.height = 480;
            // Enough rows to scroll, whatever a row's height is.
            core.generations = core.generations.concat(Array.from({
                length: 20
            }, (_, i) => ({
                        number: 659 - i,
                        timestamp: "2026-09-01 10:00:00",
                        active: false,
                        booted: false
                    })));
            cfg.enableGlow = false;
            const timeline = findChild(app, "generationTimeline");
            const list = findChild(timeline, "generationList");
            tryCompare(timeline, "travelAvailable", true);
            tryVerify(() => timeline.travelProgress > .2);
            const progress = timeline.travelProgress;
            for (let i = 0; i < 5; i++)
                timeline.updateTravel();
            verify(timeline.travelProgress >= progress, "Geometry updates must not restart travel");
            list.contentY = 30;
            wait(20);
            verify(timeline.travelEnd.y < 0);
            verify(timeline.travelAvailable, "The marker keeps traveling to the clipped next-boot row");
            tryVerify(() => timeline.travelProgress > .98, 2000);
            core.expanded = false;
            tryCompare(timeline, "travelProgress", 0);
            core.expanded = true;
            tryVerify(() => timeline.travelProgress > .1);
            list.contentY = 0;
        }
    }
}
