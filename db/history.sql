-- ClickHouse, владелец: History Service

CREATE TABLE operation_history (
    customer_id UUID,
    operation_id UUID,
    operation_type LowCardinality(String),
    status LowCardinality(String),
    amount_minor Int64,
    currency FixedString(3),
    counterparty String,
    occurred_at DateTime64(3, 'UTC'),
    event_id UUID,
    event_version UInt64
)
ENGINE = ReplacingMergeTree(event_version)
PARTITION BY toYYYYMM(occurred_at)
ORDER BY (customer_id, occurred_at, operation_id, event_id);

-- name: insert_history_item
-- scenarios: S3, S4
INSERT INTO operation_history
    (customer_id, operation_id, operation_type, status,
     amount_minor, currency, counterparty, occurred_at,
     event_id, event_version)
VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);

-- name: get_operation_history
-- scenarios: S2
SELECT operation_id, operation_type, status, amount_minor,
       currency, counterparty, occurred_at
FROM operation_history FINAL
WHERE customer_id = ?
  AND occurred_at >= ?
  AND occurred_at < ?
  AND (? = '' OR operation_type = ?)
  AND (occurred_at, operation_id) < (?, ?)
ORDER BY occurred_at DESC, operation_id DESC
LIMIT ?;
