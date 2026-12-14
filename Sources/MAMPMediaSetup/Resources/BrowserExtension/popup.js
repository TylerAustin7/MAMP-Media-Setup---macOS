"use strict";

const extension = globalThis.browser ?? globalThis.chrome;
const form = document.getElementById("site");
const hostField = document.getElementById("host");
const portField = document.getElementById("port");
const status = document.getElementById("status");
const submitButton = form.querySelector('button[type="submit"]');
const editedFields = new Set();

hostField.value = "localhost";
form.addEventListener("input", event => editedFields.add(event.target));

function isLocal(host) {
    if (typeof host !== "string") return false;
    if (["localhost", "127.0.0.1", "[::1]"].includes(host)) return true;
    return host.length <= 253 &&
        /\.(localhost|test|local)$/.test(host) &&
        host.split(".").every(label => /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label));
}

async function currentLocalURL() {
    try {
        const [tab] = await extension.tabs.query({active: true, currentWindow: true});
        if (!tab?.url) return;
        const current = new URL(tab.url);
        if (["http:", "https:"].includes(current.protocol) && isLocal(current.hostname)) {
            return current;
        }
    } catch {
        // The popup also works when the browser withholds access to the current tab.
    }
}

async function loadPreferences() {
    try {
        return await extension.storage.local.get(["host", "port"]);
    } catch {
        return {};
    }
}

async function initialize() {
    const [saved, current] = await Promise.all([loadPreferences(), currentLocalURL()]);
    if (!editedFields.has(hostField)) {
        hostField.value = current?.hostname ?? (isLocal(saved.host ?? "") ? saved.host : "localhost");
    }
    if (!editedFields.has(portField)) {
        const savedPort = Number(saved.port);
        const defaultPort = Number.isInteger(savedPort) && savedPort >= 1 && savedPort <= 65535 ? savedPort : 8443;
        portField.value = current?.protocol === "https:" ? current.port || "443" : defaultPort;
    }
}

form.addEventListener("submit", async event => {
    event.preventDefault();
    if (submitButton.disabled) return;
    const host = hostField.value.trim().toLowerCase();
    const port = Number(portField.value);
    if (!isLocal(host) || !Number.isInteger(port) || port < 1 || port > 65535) {
        status.textContent = "Choose localhost or a local site name and a valid HTTPS port.";
        return;
    }
    submitButton.disabled = true;
    status.textContent = "";
    try {
        const current = await currentLocalURL();
        const target = new URL("https://" + host + ":" + port + "/");
        if (current?.hostname === host) {
            target.pathname = current.pathname;
            target.search = current.search;
            target.hash = current.hash;
        }
        try {
            await extension.storage.local.set({host, port});
        } catch {
            // Saving preferences is optional for opening a local site.
        }
        await extension.tabs.create({url: target.href});
    } catch {
        status.textContent = "The browser could not open that local site.";
    } finally {
        submitButton.disabled = false;
    }
});

void initialize();
