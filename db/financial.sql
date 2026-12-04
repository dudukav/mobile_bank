-- PostgreSQL, владелец: Core Banking Service

CREATE TABLE accounts (
    account_id uuid PRIMARY KEY,
    customer_id uuid NOT NULL,
    account_number varchar(34) NOT NULL UNIQUE,
    currency char(3) NOT NULL,
    balance_minor bigint NOT NULL,
    reserved_minor bigint NOT NULL DEFAULT 0,
    status varchar(16) NOT NULL CHECK (status IN ('active', 'blocked', 'closed')),
    version bigint NOT NULL DEFAULT 0,
    created_at timestamptz NOT NULL DEFAULT now(),
    CHECK (reserved_minor >= 0),
    CHECK (balance_minor >= reserved_minor)
);

CREATE INDEX accounts_customer_id_idx ON accounts (customer_id, account_id);

CREATE TABLE customer_contacts (
    customer_id uuid PRIMARY KEY,
    phone_e164 varchar(16) NOT NULL UNIQUE
);

CREATE TABLE transfers (
    transfer_id uuid PRIMARY KEY,
    customer_id uuid NOT NULL,
    source_account_id uuid NOT NULL REFERENCES accounts(account_id),
    target_account_id uuid NOT NULL REFERENCES accounts(account_id),
    amount_minor bigint NOT NULL CHECK (amount_minor > 0),
    currency char(3) NOT NULL,
    status varchar(16) NOT NULL CHECK (status IN ('completed', 'rejected')),
    rejection_reason varchar(256),
    idempotency_key uuid NOT NULL,
    request_hash char(64) NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (customer_id, idempotency_key)
);

CREATE INDEX transfers_customer_created_idx ON transfers (customer_id, created_at DESC);

CREATE TABLE ledger_entries (
    entry_id uuid PRIMARY KEY,
    operation_id uuid NOT NULL,
    account_id uuid NOT NULL REFERENCES accounts(account_id),
    amount_minor bigint NOT NULL,
    currency char(3) NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (operation_id, account_id)
);

CREATE INDEX ledger_entries_account_created_idx ON ledger_entries (account_id, created_at DESC);

CREATE TABLE payment_holds (
    payment_id uuid PRIMARY KEY,
    customer_id uuid NOT NULL,
    account_id uuid NOT NULL REFERENCES accounts(account_id),
    amount_minor bigint NOT NULL CHECK (amount_minor > 0),
    currency char(3) NOT NULL,
    status varchar(16) NOT NULL CHECK (status IN ('reserved', 'completed', 'released')),
    idempotency_key uuid NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (customer_id, idempotency_key)
);

CREATE TABLE outbox_events (
    event_id uuid PRIMARY KEY,
    topic varchar(128) NOT NULL,
    event_key uuid NOT NULL,
    payload jsonb NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    published_at timestamptz
);

CREATE INDEX outbox_events_unpublished_idx ON outbox_events (created_at)
WHERE published_at IS NULL;

-- name: list_accounts_with_balances
-- scenarios: S1
SELECT account_id, account_number, currency, balance_minor,
       balance_minor - reserved_minor AS available_minor
FROM accounts
WHERE customer_id = $1 AND status <> 'closed'
ORDER BY account_id;

-- name: resolve_recipient
-- scenarios: S3
SELECT a.account_id, a.customer_id, a.currency, a.status
FROM accounts a
LEFT JOIN customer_contacts c ON c.customer_id = a.customer_id
WHERE (a.account_number = $1 OR c.phone_e164 = $1)
  AND a.status = 'active'
ORDER BY a.account_id
LIMIT 1;

-- name: get_transfer
-- scenarios: S3
SELECT transfer_id, customer_id, amount_minor, currency, status,
       rejection_reason, created_at
FROM transfers
WHERE transfer_id = $1 AND customer_id = $2;

-- name: create_transfer
-- scenarios: S3
-- Выполняется одной транзакцией после проверки идемпотентности
BEGIN;
SELECT transfer_id, request_hash, status
FROM transfers
WHERE customer_id = $1 AND idempotency_key = $2;
SELECT account_id, balance_minor, reserved_minor, currency
FROM accounts
WHERE account_id IN ($3, $4) AND status = 'active'
ORDER BY account_id
FOR UPDATE;
UPDATE accounts
SET balance_minor = balance_minor - $5, version = version + 1
WHERE account_id = $3 AND status = 'active'
  AND balance_minor - reserved_minor >= $5
RETURNING account_id;
-- Если UPDATE вернул 0 строк, сервис выполняет ROLLBACK и не продолжает транзакцию
UPDATE accounts
SET balance_minor = balance_minor + $5, version = version + 1
WHERE account_id = $4 AND status = 'active'
RETURNING account_id;
-- Если UPDATE вернул 0 строк, сервис выполняет ROLLBACK
INSERT INTO transfers
    (transfer_id, customer_id, source_account_id, target_account_id,
     amount_minor, currency, status, idempotency_key, request_hash)
VALUES ($6, $1, $3, $4, $5, $7, 'completed', $2, $8);
INSERT INTO ledger_entries
    (entry_id, operation_id, account_id, amount_minor, currency)
VALUES ($9, $6, $3, -$5, $7), ($10, $6, $4, $5, $7);
INSERT INTO outbox_events (event_id, topic, event_key, payload)
VALUES ($11, 'transfer-results', $6, $12);
COMMIT;

-- name: reserve_payment_funds
-- scenarios: S4
BEGIN;
SELECT account_id, balance_minor, reserved_minor, currency
FROM accounts
WHERE account_id = $1 AND status = 'active'
FOR UPDATE;
UPDATE accounts
SET reserved_minor = reserved_minor + $2, version = version + 1
WHERE account_id = $1 AND status = 'active'
  AND balance_minor - reserved_minor >= $2
RETURNING account_id;
-- Если UPDATE вернул 0 строк, сервис выполняет ROLLBACK
INSERT INTO payment_holds
    (payment_id, customer_id, account_id, amount_minor, currency, status, idempotency_key)
VALUES ($3, $4, $1, $2, $5, 'reserved', $6);
COMMIT;

-- name: complete_payment_funds
-- scenarios: S4
BEGIN;
SELECT payment_id, account_id, amount_minor, status
FROM payment_holds
WHERE payment_id = $1
FOR UPDATE;
WITH completed_hold AS (
    UPDATE payment_holds
    SET status = 'completed', updated_at = now()
    WHERE payment_id = $1 AND status = 'reserved'
    RETURNING account_id, amount_minor
)
UPDATE accounts a
SET balance_minor = a.balance_minor - h.amount_minor,
    reserved_minor = a.reserved_minor - h.amount_minor,
    version = a.version + 1
FROM completed_hold h
WHERE a.account_id = h.account_id
  AND a.reserved_minor >= h.amount_minor
RETURNING a.account_id;
-- При повторе completed_hold пуст, поэтому счёт повторно не изменяется
-- Если UPDATE счёта вернул 0 строк, сервис выполняет ROLLBACK
INSERT INTO ledger_entries
    (entry_id, operation_id, account_id, amount_minor, currency)
VALUES ($4, $1, $3, -$2, $5);
COMMIT;

-- name: release_payment_funds
-- scenarios: S4
BEGIN;
SELECT payment_id, account_id, amount_minor, status
FROM payment_holds
WHERE payment_id = $1
FOR UPDATE;
WITH released_hold AS (
    UPDATE payment_holds
    SET status = 'released', updated_at = now()
    WHERE payment_id = $1 AND status = 'reserved'
    RETURNING account_id, amount_minor
)
UPDATE accounts a
SET reserved_minor = a.reserved_minor - h.amount_minor,
    version = a.version + 1
FROM released_hold h
WHERE a.account_id = h.account_id
  AND a.reserved_minor >= h.amount_minor
RETURNING a.account_id;
-- При повторе released_hold пуст, поэтому счёт повторно не изменяется
-- Если UPDATE счёта вернул 0 строк, сервис выполняет ROLLBACK
COMMIT;

-- name: publish_outbox
-- scenarios: S3
SELECT event_id, topic, event_key, payload
FROM outbox_events
WHERE published_at IS NULL
ORDER BY created_at
FOR UPDATE SKIP LOCKED
LIMIT $1;

-- name: mark_outbox_published
-- scenarios: S3
UPDATE outbox_events SET published_at = now() WHERE event_id = $1;
