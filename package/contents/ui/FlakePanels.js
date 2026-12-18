.pragma library

// The on-disk cache distributes results. Keep only live panels and the last
// announced update set for each cache, never a second copy of the probe output.
const groups = new Map();

function leave(panel) {
    const group = groups.get(panel.panelKey);
    if (!group)
        return;
    group.members = group.members.filter(p => p !== panel);
    panel.panelKey = "";
    panel.pollLeader = false;
    if (!group.members.length)
        groups.delete(group.key);
    else
        elect(group);
}

function elect(group) {
    const first = group.members.reduce((a, b) => a.pollInterval <= b.pollInterval ? a : b);
    for (const panel of group.members)
        panel.pollLeader = panel === first;
}

function update(panel) {
    const key = panel.pollKey;
    if (panel.panelKey !== key) {
        leave(panel);
        if (!key)
            return;
        if (!groups.has(key))
            groups.set(key, {key, members: [], signature: ""});
        groups.get(key).members.push(panel);
        panel.panelKey = key;
    }
    if (key)
        elect(groups.get(key));
}

function check(panel, retry) {
    const group = groups.get(panel.panelKey);
    const peers = group ? group.members : [panel];
    if (peers.some(p => p.isCheckingFlake))
        return;
    const available = peers.find(p => !p.isBusy);
    if (available)
        available.checkFlakeUpdates(retry);
}

function announce(panel, signature, quiet) {
    const group = groups.get(panel.panelKey);
    const previous = group ? group.signature : panel.lastAnnouncement;
    if (signature && !quiet && !panel.settings.showNotifications)
        return false;
    if (group)
        group.signature = signature;
    else
        panel.lastAnnouncement = signature;
    return !!signature && !quiet && signature !== previous;
}
