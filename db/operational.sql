-- PostgreSQL с отдельными схемами сервисов

-- Схема identity и её таблицы создаются миграциями Keycloak
CREATE SCHEMA identity;
CREATE SCHEMA payment;
CREATE SCHEMA antifraud;
CREATE SCHEMA notification;
CREATE SCHEMA support;

CREATE TABLE identity.operation_confirmations (
    confirmation_id uuid PRIMARY KEY,
    customer_id uuid NOT NULL,
    operation_type varchar(16) NOT NULL CHECK (operation_type IN ('transfer', 'payment')),
    code_hash char(64) NOT NULL,
    expires_at timestamptz NOT NULL,
    verified_at timestamptz,
    UNIQUE (customer_id, operation_type, code_hash)
);

CREATE TABLE payment.providers (
    provider_id uuid PRIMARY KEY,
    name varchar(256) NOT NULL,
    endpoint varchar(2048) NOT NULL,
    active boolean NOT NULL DEFAULT true,
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE payment.payments (
    payment_id uuid PRIMARY KEY,
    customer_id uuid NOT NULL,
    source_account_id uuid NOT NULL,
    provider_id uuid NOT NULL REFERENCES payment.providers(provider_id),
    customer_reference varchar(128) NOT NULL,
    amount_minor bigint NOT NULL CHECK (amount_minor > 0),
    currency char(3) NOT NULL,
    status varchar(16) NOT NULL CHECK (status IN ('pending', 'completed', 'rejected')),
    external_payment_id varchar(128),
    rejection_reason varchar(256),
    idempotency_key uuid NOT NULL,
    request_hash char(64) NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (customer_id, idempotency_key)
);

CREATE INDEX payments_customer_created_idx
ON payment.payments (customer_id, created_at DESC);

CREATE TABLE payment.outbox_events (
    event_id uuid PRIMARY KEY,
    topic varchar(128) NOT NULL,
    event_key uuid NOT NULL,
    payload jsonb NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    published_at timestamptz
);

CREATE INDEX payment_outbox_unpublished_idx
ON payment.outbox_events (created_at)
WHERE published_at IS NULL;

CREATE TABLE antifraud.rules (
    rule_id uuid PRIMARY KEY,
    name varchar(256) NOT NULL,
    version integer NOT NULL,
    expression jsonb NOT NULL,
    active boolean NOT NULL DEFAULT true,
    UNIQUE (name, version)
);

CREATE TABLE antifraud.decisions (
    decision_id uuid PRIMARY KEY,
    operation_id uuid NOT NULL,
    operation_type varchar(16) NOT NULL CHECK (operation_type IN ('transfer', 'payment')),
    decision varchar(16) NOT NULL CHECK (decision IN ('allow', 'deny', 'review')),
    matched_rules uuid[] NOT NULL DEFAULT '{}',
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (operation_id)
);

CREATE TABLE antifraud.manual_reviews (
    review_id uuid PRIMARY KEY,
    operation_id uuid NOT NULL UNIQUE,
    status varchar(16) NOT NULL CHECK (status IN ('pending', 'allowed', 'denied')),
    employee_id uuid,
    idempotency_key uuid,
    comment varchar(1000),
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (review_id, idempotency_key)
);

CREATE TABLE notification.jobs (
    notification_id uuid PRIMARY KEY,
    event_id uuid NOT NULL UNIQUE,
    customer_id uuid NOT NULL,
    channel varchar(16) NOT NULL CHECK (channel IN ('push', 'sms')),
    status varchar(16) NOT NULL CHECK (status IN ('pending', 'accepted', 'delivered', 'failed')),
    provider_message_id varchar(256),
    payload jsonb NOT NULL,
    attempt_count integer NOT NULL DEFAULT 0,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX notification_jobs_pending_idx
ON notification.jobs (created_at)
WHERE status IN ('pending', 'accepted');

CREATE TABLE support.audit_log (
    audit_id uuid PRIMARY KEY,
    employee_id uuid NOT NULL,
    operation_id uuid NOT NULL,
    action varchar(128) NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);

-- name: get_provider
-- scenarios: S4
SELECT provider_id, name, endpoint, active, updated_at
FROM payment.providers
WHERE provider_id = $1;

-- name: create_payment
-- scenarios: S4
INSERT INTO payment.payments
    (payment_id, customer_id, source_account_id, provider_id,
     customer_reference, amount_minor, currency, status,
     idempotency_key, request_hash)
VALUES ($1, $2, $3, $4, $5, $6, $7, 'pending', $8, $9)
ON CONFLICT (customer_id, idempotency_key) DO NOTHING;

-- name: get_payment
-- scenarios: S4
SELECT payment_id, customer_id, provider_id, amount_minor, currency,
       status, external_payment_id, rejection_reason, created_at
FROM payment.payments
WHERE payment_id = $1;

-- name: complete_payment
-- scenarios: S4
BEGIN;
UPDATE payment.payments
SET status = $2, external_payment_id = $3,
    rejection_reason = $4, updated_at = now()
WHERE payment_id = $1;
INSERT INTO payment.outbox_events (event_id, topic, event_key, payload)
VALUES ($5, 'payment-results', $1, $6);
COMMIT;

-- name: publish_payment_outbox
-- scenarios: S4
SELECT event_id, topic, event_key, payload
FROM payment.outbox_events
WHERE published_at IS NULL
ORDER BY created_at
FOR UPDATE SKIP LOCKED
LIMIT $1;

-- name: mark_payment_outbox_published
-- scenarios: S4
UPDATE payment.outbox_events SET published_at = now() WHERE event_id = $1;

-- name: check_rules
-- scenarios: S3, S4
SELECT rule_id, name, version, expression
FROM antifraud.rules
WHERE active = true
ORDER BY name, version DESC;

-- name: save_decision
-- scenarios: S3, S4
INSERT INTO antifraud.decisions
    (decision_id, operation_id, operation_type, decision, matched_rules)
VALUES ($1, $2, $3, $4, $5)
ON CONFLICT (operation_id) DO NOTHING;

-- name: get_manual_review
-- scenarios: S3, S4
SELECT review_id, operation_id, status, employee_id, comment, created_at
FROM antifraud.manual_reviews
WHERE review_id = $1;

-- name: complete_manual_review
-- scenarios: S3, S4
UPDATE antifraud.manual_reviews
SET status = $2, employee_id = $3, idempotency_key = $4,
    comment = $5, updated_at = now()
WHERE review_id = $1 AND status = 'pending';

-- name: create_notification
-- scenarios: S3, S4, S5
INSERT INTO notification.jobs
    (notification_id, event_id, customer_id, channel, status, payload)
VALUES ($1, $2, $3, $4, 'pending', $5)
ON CONFLICT (event_id) DO NOTHING;

-- name: update_delivery_status
-- scenarios: S5
UPDATE notification.jobs
SET status = $2, provider_message_id = $3,
    attempt_count = attempt_count + 1, updated_at = now()
WHERE notification_id = $1;

-- name: insert_support_audit
-- scenarios: S3, S4
INSERT INTO support.audit_log
    (audit_id, employee_id, operation_id, action)
VALUES ($1, $2, $3, $4);

-- name: verify_operation_confirmation
-- scenarios: S3, S4
INSERT INTO identity.operation_confirmations
    (confirmation_id, customer_id, operation_type, code_hash, expires_at, verified_at)
VALUES ($1, $2, $3, $4, $5, now())
ON CONFLICT (customer_id, operation_type, code_hash)
DO UPDATE SET verified_at = COALESCE(identity.operation_confirmations.verified_at, now())
WHERE identity.operation_confirmations.expires_at > now()
RETURNING confirmation_id;
