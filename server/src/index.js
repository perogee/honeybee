// Copyright 2026 perogee
// Licensed under GPLv2 or any later version

// The shared honeycombs of Honeybee. The files are in KV, the list and the download counts in D1.
// Nothing about the people who share, download or vote is kept: no addresses, no accounts, no
// device IDs. Votes and reports are totals; which way a phone voted, or what it reported, is
// only known by that phone. Who may change a shared honeycomb is only known by a random key that
// the sharing phone made and keeps; the database has a hash of it.

const MaxFileSize = 5 * 1024 * 1024;
const MaxStored = 900 * 1024 * 1024; // KV has 1 GB on the free plan.
const MaxSharesPerDay = 300;         // For everyone together
const MaxName = 100;
const MaxDescription = 300;
const MaxListed = 200;
const HideAt = 5; // Reports that take one off the list, until the admin looks at it

export default {
    async fetch(request, env) {
        try {
            return await handle(request, env);
        } catch (error) {
            return problem(500, "Something went wrong on the server.");
        }
    },
};

async function handle(request, env) {
    const url = new URL(request.url);
    const parts = url.pathname.split("/").filter((part) => part.length > 0);
    if (parts[0] !== "v1") {
        return problem(404, "There's nothing here.");
    }
    const method = request.method;
    if (parts[1] === "list" && parts.length === 2 && method === "GET") {
        return list(url, env);
    }
    if (parts[1] === "file" && parts.length === 3 && method === "GET") {
        return download(parts[2], env);
    }
    if (parts[1] === "share" && parts.length === 2 && method === "POST") {
        return share(request, env, null);
    }
    if (parts[1] === "share" && parts.length === 3 && method === "PUT") {
        return share(request, env, parts[2]);
    }
    if (parts[1] === "share" && parts.length === 3 && method === "DELETE") {
        return remove(request, env, parts[2]);
    }
    if (parts[1] === "vote" && parts.length === 3 && method === "POST") {
        return vote(request, env, parts[2]);
    }
    if (parts[1] === "report" && parts.length === 3 && method === "POST") {
        return report(request, env, parts[2]);
    }
    if (parts[1] === "reported" && parts.length === 2 && method === "GET") {
        return reported(request, env);
    }
    if (parts[1] === "unhide" && parts.length === 3 && method === "POST") {
        return unhide(request, env, parts[2]);
    }
    return problem(404, "There's nothing here.");
}

async function list(url, env) {
    const game = (url.searchParams.get("game") || "").toUpperCase();
    if (!/^[0-9A-F]{16}$/.test(game)) {
        return problem(400, "That isn't a title ID.");
    }
    const { results } = await env.DB.prepare(
        "SELECT id, name, description, downloads, MAX(ups - downs, 0) AS score, version, size, " +
            "updated FROM honeycombs WHERE game = ? AND reports < ? " +
            "ORDER BY score DESC, downloads DESC, updated DESC LIMIT ?",
    )
        .bind(game, HideAt, MaxListed)
        .all();
    return json({ honeycombs: results });
}

async function download(id, env) {
    if (!isId(id)) {
        return problem(404, "That honeycomb isn't shared anymore.");
    }
    const row = await env.DB.prepare("SELECT reports FROM honeycombs WHERE id = ?").bind(id).first();
    if (!row || row.reports >= HideAt) {
        return problem(404, "That honeycomb isn't shared anymore.");
    }
    const file = await env.FILES.get(id, "arrayBuffer");
    if (!file) {
        return problem(404, "That honeycomb isn't shared anymore.");
    }
    await env.DB.prepare("UPDATE honeycombs SET downloads = downloads + 1 WHERE id = ?")
        .bind(id)
        .run();
    return new Response(file, {
        headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
    });
}

/** A new one if `id` is null, else a new version of that one. */
async function share(request, env, id) {
    const key = request.headers.get("X-Owner-Key") || "";
    if (!/^[0-9a-f]{64}$/.test(key)) {
        return problem(400, "The key is missing.");
    }
    if (env.SHARE_LIMIT) {
        // Counted for a minute by Cloudflare, and never stored by this server
        const address = request.headers.get("CF-Connecting-IP") || "";
        const { success } = await env.SHARE_LIMIT.limit({ key: address });
        if (!success) {
            return problem(429, "Too many at once. Try again in a minute.");
        }
    }
    const length = Number(request.headers.get("Content-Length") || 0);
    if (length > MaxFileSize) {
        return problem(413, "The honeycomb is too big to share (5 MB at most).");
    }
    const body = await request.arrayBuffer();
    if (body.byteLength > MaxFileSize) {
        return problem(413, "The honeycomb is too big to share (5 MB at most).");
    }
    const read = readHoneycomb(body);
    if (read.error) {
        return problem(400, read.error);
    }
    const owner = await hash(key);
    const now = Math.floor(Date.now() / 1000);

    if (id !== null) {
        const row = await findOwned(env, id, owner);
        if (row.response) {
            return row.response;
        }
        if (read.game !== row.game) {
            return problem(400, "That's a honeycomb for another game.");
        }
        const stored = await storedSize(env);
        if (stored - row.size + body.byteLength > MaxStored) {
            return problem(507, "There's no more room for shared honeycombs.");
        }
        await env.FILES.put(id, body);
        await env.DB.prepare(
            "UPDATE honeycombs SET name = ?, description = ?, size = ?, version = version + 1, " +
                "updated = ? WHERE id = ?",
        )
            .bind(read.name, read.description, body.byteLength, now, id)
            .run();
        return json({ id, version: row.version + 1 });
    }

    const today = await env.DB.prepare("SELECT COUNT(*) AS count FROM honeycombs WHERE created > ?")
        .bind(now - 24 * 60 * 60)
        .first();
    if (today.count >= MaxSharesPerDay) {
        return problem(429, "Many honeycombs were shared today. Try again tomorrow.");
    }
    if ((await storedSize(env)) + body.byteLength > MaxStored) {
        return problem(507, "There's no more room for shared honeycombs.");
    }
    const new_id = randomId();
    await env.FILES.put(new_id, body);
    await env.DB.prepare(
        "INSERT INTO honeycombs (id, game, name, description, size, owner, created, updated) " +
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
    )
        .bind(new_id, read.game, read.name, read.description, body.byteLength, owner, now, now)
        .run();
    return json({ id: new_id, version: 1 });
}

/**
 * A phone's vote changes from `from` to `to`: 1 up, -1 down, 0 none. The phone remembers its
 * vote; the server only keeps the totals.
 */
async function vote(request, env, id) {
    if (!isId(id)) {
        return problem(404, "That honeycomb isn't shared anymore.");
    }
    if (env.VOTE_LIMIT) {
        // Counted for a minute by Cloudflare, and never stored by this server
        const address = request.headers.get("CF-Connecting-IP") || "";
        const { success } = await env.VOTE_LIMIT.limit({ key: address });
        if (!success) {
            return problem(429, "Too many at once. Try again in a minute.");
        }
    }
    let body;
    try {
        body = await request.json();
    } catch {
        return problem(400, "That isn't a vote.");
    }
    const from = body && body.from;
    const to = body && body.to;
    if (![-1, 0, 1].includes(from) || ![-1, 0, 1].includes(to) || from === to) {
        return problem(400, "That isn't a vote.");
    }
    const ups = (to === 1 ? 1 : 0) - (from === 1 ? 1 : 0);
    const downs = (to === -1 ? 1 : 0) - (from === -1 ? 1 : 0);
    const row = await env.DB.prepare(
        "UPDATE honeycombs SET ups = MAX(ups + ?, 0), downs = MAX(downs + ?, 0) WHERE id = ? " +
            "RETURNING MAX(ups - downs, 0) AS score",
    )
        .bind(ups, downs, id)
        .first();
    if (!row) {
        return problem(404, "That honeycomb isn't shared anymore.");
    }
    return json({ score: row.score });
}

/** Once per phone; the phone remembers it. At HideAt it's off the list. */
async function report(request, env, id) {
    if (!isId(id)) {
        return problem(404, "That honeycomb isn't shared anymore.");
    }
    if (env.REPORT_LIMIT) {
        // Counted for a minute by Cloudflare, and never stored by this server
        const address = request.headers.get("CF-Connecting-IP") || "";
        const { success } = await env.REPORT_LIMIT.limit({ key: address });
        if (!success) {
            return problem(429, "Too many at once. Try again in a minute.");
        }
    }
    const row = await env.DB.prepare(
        "UPDATE honeycombs SET reports = reports + 1 WHERE id = ? RETURNING reports",
    )
        .bind(id)
        .first();
    if (!row) {
        return problem(404, "That honeycomb isn't shared anymore.");
    }
    return json({ hidden: row.reports >= HideAt });
}

/** For the admin: the ones with reports, the most first */
async function reported(request, env) {
    if (!isAdmin(request, env)) {
        return problem(403, "Only the admin can see that.");
    }
    const { results } = await env.DB.prepare(
        "SELECT id, game, name, description, reports, downloads, updated FROM honeycombs " +
            "WHERE reports > 0 ORDER BY reports DESC LIMIT ?",
    )
        .bind(MaxListed)
        .all();
    return json({ hide_at: HideAt, honeycombs: results });
}

/** For the admin: back on the list, its reports forgotten */
async function unhide(request, env, id) {
    if (!isAdmin(request, env)) {
        return problem(403, "Only the admin can do that.");
    }
    const row = await env.DB.prepare("UPDATE honeycombs SET reports = 0 WHERE id = ? RETURNING id")
        .bind(id)
        .first();
    if (!row) {
        return problem(404, "That honeycomb isn't shared anymore.");
    }
    return json({ unhidden: id });
}

function isAdmin(request, env) {
    const key = request.headers.get("X-Owner-Key") || "";
    return Boolean(env.ADMIN_KEY) && key.length > 0 && key === env.ADMIN_KEY;
}

/** By the phone that shared it, or with the admin key. */
async function remove(request, env, id) {
    const key = request.headers.get("X-Owner-Key") || "";
    const admin = isAdmin(request, env);
    if (!admin && !/^[0-9a-f]{64}$/.test(key)) {
        return problem(400, "The key is missing.");
    }
    if (!isId(id)) {
        return problem(404, "That honeycomb isn't shared anymore.");
    }
    if (!admin) {
        const row = await findOwned(env, id, await hash(key));
        if (row.response) {
            return row.response;
        }
    }
    await env.DB.prepare("DELETE FROM honeycombs WHERE id = ?").bind(id).run();
    await env.FILES.delete(id);
    return json({ removed: id });
}

async function findOwned(env, id, owner) {
    if (!isId(id)) {
        return { response: problem(404, "That honeycomb isn't shared anymore.") };
    }
    const row = await env.DB.prepare("SELECT game, size, version, owner FROM honeycombs WHERE id = ?")
        .bind(id)
        .first();
    if (!row) {
        return { response: problem(404, "That honeycomb isn't shared anymore.") };
    }
    if (row.owner !== owner) {
        return { response: problem(403, "Only the phone that shared it can change it.") };
    }
    return row;
}

async function storedSize(env) {
    const row = await env.DB.prepare("SELECT COALESCE(SUM(size), 0) AS size FROM honeycombs").first();
    return row.size;
}

/** What the list shows, from the file itself. The app checks the rest when it opens one. */
function readHoneycomb(body) {
    let file;
    try {
        file = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(body));
    } catch {
        return { error: "This isn't a honeycomb." };
    }
    if (typeof file !== "object" || file === null || typeof file.honeycomb !== "number") {
        return { error: "This isn't a honeycomb." };
    }
    if (typeof file.game !== "string" || !/^[0-9A-F]{16}$/.test(file.game)) {
        return { error: "Only a honeycomb made for a game can be shared." };
    }
    if (typeof file.name !== "string") {
        return { error: "This isn't a honeycomb." };
    }
    const name = cut(file.name.trim(), MaxName);
    if (name.length === 0) {
        return { error: "The honeycomb needs a name." };
    }
    const description =
        typeof file.description === "string" ? cut(file.description.trim(), MaxDescription) : "";
    return { game: file.game, name, description };
}

/** At most `count` characters, not cutting one in half */
function cut(text, count) {
    return Array.from(text).slice(0, count).join("");
}

function isId(id) {
    return /^[0-9a-z]{12}$/.test(id);
}

function randomId() {
    const letters = "0123456789abcdefghijklmnopqrstuvwxyz";
    const bytes = crypto.getRandomValues(new Uint8Array(12));
    return Array.from(bytes, (byte) => letters[byte % letters.length]).join("");
}

async function hash(text) {
    const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
    return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

function json(value, headers = {}) {
    return new Response(JSON.stringify(value), {
        headers: { "Content-Type": "application/json", "Cache-Control": "no-store", ...headers },
    });
}

function problem(status, message) {
    return new Response(JSON.stringify({ error: message }), {
        status,
        headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
    });
}
