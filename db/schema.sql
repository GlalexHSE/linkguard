CREATE TABLE IF NOT EXISTS links (
    id           SERIAL PRIMARY KEY,
    code         VARCHAR(16)  NOT NULL UNIQUE,
    target_url   TEXT         NOT NULL,
    status       VARCHAR(16)  NOT NULL DEFAULT 'pending'
                 CHECK (status IN ('pending', 'clean', 'malicious')),
    verdict      TEXT,
    created_at   TIMESTAMPTZ  NOT NULL DEFAULT now(),
    checked_at   TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS links_status_idx ON links (status);

CREATE TABLE IF NOT EXISTS roles (
    name         VARCHAR(32)  PRIMARY KEY
);

CREATE TABLE IF NOT EXISTS role_permissions (
    role         VARCHAR(32)  NOT NULL REFERENCES roles (name) ON DELETE CASCADE,
    permission   VARCHAR(32)  NOT NULL,
    PRIMARY KEY (role, permission)
);

CREATE TABLE IF NOT EXISTS users (
    login         VARCHAR(32)  PRIMARY KEY,
    password_hash TEXT         NOT NULL,
    role          VARCHAR(32)  NOT NULL REFERENCES roles (name)
);

INSERT INTO roles VALUES ('admin'), ('editor'), ('viewer') ON CONFLICT DO NOTHING;

INSERT INTO role_permissions VALUES
    ('admin',  'links.read'), ('admin',  'links.create'), ('admin', 'links.edit'),
    ('admin',  'links.delete'), ('admin', 'users.manage'),
    ('editor', 'links.read'), ('editor', 'links.create'), ('editor', 'links.edit'),
    ('viewer', 'links.read')
ON CONFLICT DO NOTHING;
