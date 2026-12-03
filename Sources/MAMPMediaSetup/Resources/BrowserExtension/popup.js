"use strict";

const extension = globalThis.browser ?? globalThis.chrome;
const form = document.getElementById("site");
const hostField = document.getElementById("host");
const portField = document.getElementById("port");
const status = document.getElementById("status");

function isLocal(host) {
    if (["localhost", "127.0.0.1", "[::1]"].includes(host)) return true;
    return host.length <= 253 &&
        /\.(localhost|test|local)$/.test(host) &&
        host.split(".").every(label => /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label));
}

async function initialize() {
    const saved = await extension.storage.local.get(["host", "port"]);
    hostField.value = saved.host ?? "localhost";
    portField.value = saved.port ?? "8443";
    const [tab] = await extension.tabs.query({active: true, currentWindow: true});
    if (!tab?.url) return;
    const current = new URL(tab.url);
    if (["http:", "https:"].includes(current.protocol) && isLocal(current.hostname)) {
        hostField.value = current.hostname;
        if (current.protocol === "https:") portField.value = current.port || "443";
    }
}

form.addEventListener("submit", async event => {
    event.preventDefault();
    const host = hostField.value.trim().toLowerCase();
    const port = Number(portField.value);
    if (!isLocal(host) || !Number.isInteger(port) || port < 1 || port > 65535) {
        status.textContent = "Choose localhost or a local site name and a valid HTTPS port.";
        return;
    }
    try {
        const [tab] = await extension.tabs.query({active: true, currentWindow: true});
        const current = tab?.url ? new URL(tab.url) : undefined;
        const target = new URL("https://" + host + ":" + port + "/");
        if (current?.hostname === host && ["http:", "https:"].includes(current.protocol)) {
            target.pathname = current.pathname;
            target.search = current.search;
            target.hash = current.hash;
        }
        await extension.storage.local.set({host, port});
        await extension.tabs.create({url: target.href});
    } catch {
        status.textContent = "The browser could not open that local site.";
    }
});

initialize().catch(() => {
    hostField.value ||= "localhost";
    portField.value ||= "8443";
});
