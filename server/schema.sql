-- The shared honeycombs. Nothing about the people who share or download them is kept.
CREATE TABLE IF NOT EXISTS honeycombs (
    id TEXT PRIMARY KEY,
    game TEXT NOT NULL,               -- Title ID, 16 hex digits
    name TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    size INTEGER NOT NULL,            -- Of the file, in bytes
    version INTEGER NOT NULL DEFAULT 1,
    downloads INTEGER NOT NULL DEFAULT 0,
    ups INTEGER NOT NULL DEFAULT 0,   -- Thumbs up and down, as totals only
    downs INTEGER NOT NULL DEFAULT 0,
    reports INTEGER NOT NULL DEFAULT 0, -- As a total only; hidden from the list at HideAt
    owner TEXT NOT NULL,              -- SHA-256 of the random key the sharing phone keeps
    created INTEGER NOT NULL,
    updated INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS by_game ON honeycombs (game, downloads DESC, updated DESC);
