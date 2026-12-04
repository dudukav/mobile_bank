# Redis

Redis хранит только справочник поставщиков и не используется как источник финансовых данных

## Ключ справочника поставщика

```text
provider:{providerId}
```

Значение хранится как JSON:

```json
{
  "providerId": "uuid",
  "name": "Поставщик",
  "endpoint": "https://provider.example",
  "active": true,
  "updatedAt": "2026-12-03T10:00:00Z"
}
```

Чтение для сценария S4:

```text
GET provider:{providerId}
```

Запись после чтения из PostgreSQL:

```text
SET provider:{providerId} <json> EX 300
```

Удаление после изменения справочника:

```text
DEL provider:{providerId}
```

Промах кэша безопасно повторяется. Запись и удаление также можно повторять, потому что они задают конечное состояние ключа
