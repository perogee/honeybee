// Copyright 2026 perogee
// Licensed under GPLv2 or any later version

// The shared honeycombs of Honeybee. The files are in a private Backblaze B2 bucket, the list and
// the download counts in D1.
// Nothing about the people who share, download or vote is kept: no addresses, no accounts, no
// device IDs. Votes and reports are totals; which way a phone voted, or what it reported, is
// only known by that phone. Who may change a shared honeycomb is only known by a random key that
// the sharing phone made and keeps; the database has a hash of it.

const MaxFileSize = 64 * 1024 * 1024; // Packed, and the same again for what's inside
const MaxText = 16 * 1024 * 1024;     // honeycomb.json inside it, read here for the list
const MaxImageSide = 1024;            // In pixels. Honeybee makes them 384 at most.
// B2 has 10 GB for free, and keeps a replaced file for a day.
const MaxStored = 8 * 1024 * 1024 * 1024;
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
    const file = await storage(env, "GET", id);
    if (file.status === 404) {
        return problem(404, "That honeycomb isn't shared anymore.");
    }
    if (!file.ok) {
        throw new Error("The storage didn't answer.");
    }
    await env.DB.prepare("UPDATE honeycombs SET downloads = downloads + 1 WHERE id = ?")
        .bind(id)
        .run();
    return new Response(file.body, {
        headers: {
            "Content-Type": file.headers.get("Content-Type") || "application/octet-stream",
            "Cache-Control": "no-store",
        },
    });
}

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
        return problem(413, "The honeycomb is too big to share (64 MB at most).");
    }
    const body = await request.arrayBuffer();
    if (body.byteLength > MaxFileSize) {
        return problem(413, "The honeycomb is too big to share (64 MB at most).");
    }
    const read = await readHoneycomb(body);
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
        await putFile(env, id, body, read.type);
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
    await putFile(env, new_id, body, read.type);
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
    await deleteFile(env, id);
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

async function putFile(env, id, body, type) {
    const answer = await storage(env, "PUT", id, body, type);
    if (!answer.ok) {
        throw new Error("The storage didn't take it.");
    }
}

async function deleteFile(env, id) {
    const answer = await storage(env, "DELETE", id);
    if (!answer.ok && answer.status !== 404) {
        throw new Error("The storage didn't delete it.");
    }
}

/**
 * A request to the bucket, through B2's S3-compatible API, signed with AWS Signature Version 4.
 * The key is a Cloudflare secret, and only works for this bucket.
 */
async function storage(env, method, id, body = null, type = "") {
    const host = env.B2_ENDPOINT;
    const region = host.split(".")[1];
    const path = `/${env.B2_BUCKET}/${id}`;
    const time = new Date().toISOString().replace(/[-:]/g, "").replace(/\.\d+/, "");
    const day = time.slice(0, 8);
    const scope = `${day}/${region}/s3/aws4_request`;
    const signed = "host;x-amz-content-sha256;x-amz-date";
    const request = [
        method,
        path,
        "",
        `host:${host}`,
        "x-amz-content-sha256:UNSIGNED-PAYLOAD",
        `x-amz-date:${time}`,
        "",
        signed,
        "UNSIGNED-PAYLOAD",
    ].join("\n");
    const text = ["AWS4-HMAC-SHA256", time, scope, toHex(await sha256(request))].join("\n");
    let key = new TextEncoder().encode(`AWS4${env.B2_KEY}`);
    for (const part of [day, region, "s3", "aws4_request"]) {
        key = await hmac(key, part);
    }
    const signature = toHex(await hmac(key, text));
    const headers = {
        "x-amz-content-sha256": "UNSIGNED-PAYLOAD",
        "x-amz-date": time,
        Authorization:
            `AWS4-HMAC-SHA256 Credential=${env.B2_KEY_ID}/${scope}, ` +
            `SignedHeaders=${signed}, Signature=${signature}`,
    };
    if (type) {
        headers["Content-Type"] = type;
    }
    return fetch(`https://${host}${path}`, { method, headers, body });
}

async function sha256(text) {
    return new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text)));
}

async function hmac(key, text) {
    const imported = await crypto.subtle.importKey(
        "raw",
        key,
        { name: "HMAC", hash: "SHA-256" },
        false,
        ["sign"],
    );
    return new Uint8Array(
        await crypto.subtle.sign("HMAC", imported, new TextEncoder().encode(text)),
    );
}

function toHex(bytes) {
    return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

async function storedSize(env) {
    const row = await env.DB.prepare("SELECT COALESCE(SUM(size), 0) AS size FROM honeycombs").first();
    return row.size;
}

/** What the list shows, from the file itself. The app checks the rest when it opens one. */
async function readHoneycomb(body) {
    // A zip archive with honeycomb.json and the images and fonts it uses, nothing else. Older
    // versions of Honeybee sent only the text, which can't be checked this well.
    const bytes = new Uint8Array(body);
    if (bytes.length < 4 || new DataView(body).getUint32(0, true) !== 0x04034b50) {
        return { error: "Update Honeybee to share honeycombs." };
    }
    const archive = await readArchive(bytes);
    if (archive.error) {
        return archive;
    }
    let file;
    try {
        file = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(archive.text));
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
    // Every image and font in the archive is used, and every one used is there.
    const used = new Set();
    for (const [key, folder] of [
        ["images", "images/"],
        ["fonts", "fonts/"],
    ]) {
        const files = file[key] ?? {};
        if (typeof files !== "object" || files === null || Array.isArray(files)) {
            return { error: "This isn't a honeycomb." };
        }
        for (const path of Object.values(files)) {
            if (typeof path !== "string" || !path.startsWith(folder) || !archive.files.has(path)) {
                return { error: "This isn't a honeycomb." };
            }
            used.add(path);
        }
    }
    if (used.size !== archive.files.size) {
        return { error: "This honeycomb has files it doesn't use." };
    }
    const name = cut(file.name.trim(), MaxName);
    if (name.length === 0) {
        return { error: "The honeycomb needs a name." };
    }
    const description =
        typeof file.description === "string" ? cut(file.description.trim(), MaxDescription) : "";
    return { game: file.game, name, description, type: "application/zip" };
}

/**
 * Checks every file in a zip archive: honeycomb.json, images/<number>.png that are sound PNGs
 * and fonts/<number> that look like sound fonts. Returns the text and the names of the others.
 */
async function readArchive(bytes) {
    const broken = { error: "This isn't a honeycomb." };
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    let end = bytes.length - 22;
    const lowest = Math.max(end - 65535, 0);
    while (end >= lowest && view.getUint32(end, true) !== 0x06054b50) {
        end--;
    }
    if (end < lowest) {
        return broken;
    }
    const count = view.getUint16(end + 10, true);
    let at = view.getUint32(end + 16, true);
    let total = 0;
    let text = null;
    const files = new Set();
    for (let i = 0; i < count; i++) {
        if (at + 46 > end || view.getUint32(at, true) !== 0x02014b50) {
            return broken;
        }
        const flags = view.getUint16(at + 8, true);
        const method = view.getUint16(at + 10, true);
        const packedSize = view.getUint32(at + 20, true);
        const size = view.getUint32(at + 24, true);
        const nameSize = view.getUint16(at + 28, true);
        const skip = nameSize + view.getUint16(at + 30, true) + view.getUint16(at + 32, true);
        const offset = view.getUint32(at + 42, true);
        const name = new TextDecoder().decode(bytes.subarray(at + 46, at + 46 + nameSize));
        at += 46 + skip;
        total += size;
        if (total > MaxFileSize) {
            return { error: "The honeycomb is too big to share (64 MB at most)." };
        }
        if ((flags & 1) !== 0 || (method !== 0 && method !== 8)) {
            return broken;
        }
        if (offset + 30 > bytes.length || view.getUint32(offset, true) !== 0x04034b50) {
            return broken;
        }
        const start =
            offset + 30 + view.getUint16(offset + 26, true) + view.getUint16(offset + 28, true);
        if (start + packedSize > bytes.length) {
            return broken;
        }
        const packed = bytes.subarray(start, start + packedSize);

        if (name === "honeycomb.json" && text === null) {
            if (size > MaxText) {
                return broken;
            }
            text = method === 0 ? packed : await inflate(packed, size, size);
            if (!text || text.length !== size) {
                return broken;
            }
        } else if (/^images\/[0-9]{1,5}\.png$/.test(name) && !files.has(name)) {
            // Saved as they are, since PNGs are packed already
            if (method !== 0 || packedSize !== size || !isSoundPng(packed)) {
                return { error: "An image in this honeycomb isn't a sound PNG." };
            }
        } else if (/^fonts\/[0-9]{1,5}$/.test(name) && !files.has(name)) {
            // The tables are listed at the start. Only that much is unpacked.
            const keep = Math.min(size, 1024 * 1024);
            const head =
                method === 0 ? packed.subarray(0, keep) : await inflate(packed, size, keep);
            if (!head || head.length !== keep || !isSoundFont(head, size)) {
                return { error: "A font in this honeycomb isn't a sound font." };
            }
        } else {
            return { error: "This honeycomb has files that don't belong in one." };
        }
        if (name !== "honeycomb.json") {
            files.add(name);
        }
    }
    return text ? { text, files } : broken;
}

/** Chunks from the size to the end, and nothing after it. The phone also checks the checksums. */
function isSoundPng(bytes) {
    const signature = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
    if (bytes.length < 8 || signature.some((value, i) => bytes[i] !== value)) {
        return false;
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    let at = 8;
    let first = true;
    let pixels = false;
    while (at + 12 <= bytes.length) {
        const length = view.getUint32(at);
        const type = String.fromCharCode(...bytes.subarray(at + 4, at + 8));
        if (length > bytes.length - at - 12 || !/^[A-Za-z]{4}$/.test(type)) {
            return false;
        }
        if (first) {
            const width = view.getUint32(at + 8);
            const height = view.getUint32(at + 12);
            if (type !== "IHDR" || length !== 13 || width === 0 || height === 0) {
                return false;
            }
            if (width > MaxImageSide || height > MaxImageSide) {
                return false;
            }
            first = false;
        }
        pixels ||= type === "IDAT";
        at += 12 + length;
        if (type === "IEND") {
            return at === bytes.length && pixels;
        }
    }
    return false;
}

/** TrueType, OpenType or WOFF, from its start: its tables have to be inside the file. */
function isSoundFont(start, size) {
    if (start.length < 12) {
        return false;
    }
    const view = new DataView(start.buffer, start.byteOffset, start.byteLength);
    const tables = (at) => {
        if (at + 12 > start.length) {
            return false;
        }
        const count = view.getUint16(at + 4);
        if (count === 0 || count > 256 || at + 12 + count * 16 > start.length) {
            return false;
        }
        for (let i = 0; i < count; i++) {
            const record = at + 12 + i * 16;
            if (view.getUint32(record + 8) + view.getUint32(record + 12) > size) {
                return false;
            }
        }
        return true;
    };
    const tag = String.fromCharCode(...start.subarray(0, 4));
    if (view.getUint32(0) === 0x00010000 || tag === "true" || tag === "OTTO") {
        return tables(0);
    }
    if (tag === "ttcf") {
        const count = view.getUint32(8);
        if (count === 0 || count > 256 || 12 + count * 4 > start.length) {
            return false;
        }
        for (let i = 0; i < count; i++) {
            if (!tables(view.getUint32(12 + i * 4))) {
                return false;
            }
        }
        return true;
    }
    if (tag === "wOFF" || tag === "wOF2") {
        const count = view.getUint16(12);
        return view.getUint32(8) === size && count > 0 && count <= 256;
    }
    return false;
}

/**
 * The first `keep` bytes of what's packed, which is `size` bytes. Stops early, so a lying
 * archive can't fill the memory.
 */
async function inflate(packed, size, keep) {
    try {
        const stream = new Blob([packed])
            .stream()
            .pipeThrough(new DecompressionStream("deflate-raw"));
        const reader = stream.getReader();
        const out = new Uint8Array(keep);
        let length = 0;
        for (;;) {
            const { done, value } = await reader.read();
            if (done) {
                return length === size ? out.subarray(0, length) : null;
            }
            if (length + value.length > keep) {
                await reader.cancel();
                if (keep === size) {
                    return null; // Bigger than it says
                }
                out.set(value.subarray(0, keep - length), length);
                return out;
            }
            out.set(value, length);
            length += value.length;
        }
    } catch {
        return null;
    }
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
