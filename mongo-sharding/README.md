# mongo-sharding

## Как запустить стенд

Если нужно начать с нуля, удалите старые контейнеры и тома:

```bash
docker compose down -v
```

Поднимите сервисы MongoDB:

```bash
docker compose up -d configsvr shard1 shard2 mongos
```

Проверьте, что контейнеры запустились:

```bash
docker compose ps
```

## Инициализация шардирования

Запустите скрипт инициализации:

```bash
./scripts/init-sharding.sh
```

Скрипт:

- инициализирует `config_server`;
- инициализирует `shard1` и `shard2`;
- добавляет оба шарда в кластер;
- включает sharding для базы `somedb`;
- шардирует коллекцию `somedb.helloDoc` по полю `name` с `hashed`-ключом.

## Заполнение тестовыми данными

Загрузите тестовые данные:

```bash
./scripts/mongo-init.sh
```

Скрипт вставляет `1000` документов в коллекцию `somedb.helloDoc` через `mongos`.

## Проверка

### Проверка статуса шардирования

```bash
docker compose exec -T mongos mongosh --port 27020 --quiet --eval 'sh.status()'
```

### Проверка общего количества документов

```bash
docker compose exec -T mongos mongosh --port 27020 --quiet --eval 'db.getSiblingDB("somedb").helloDoc.countDocuments({})'
```

Ожидаемый результат:

```text
1000
```

### Проверка количества документов на первом шарде

```bash
docker compose exec -T shard1 mongosh --port 27018 --quiet --eval 'db.getSiblingDB("somedb").helloDoc.countDocuments({})'
```

Пример результата:

```text
492
```

### Проверка количества документов на втором шарде

```bash
docker compose exec -T shard2 mongosh --port 27019 --quiet --eval 'db.getSiblingDB("somedb").helloDoc.countDocuments({})'
```

Пример результата:

```text
508
```

### Проверка распределения данных по шардам

```bash
docker compose exec -T mongos mongosh --port 27020 --quiet --eval 'db.getSiblingDB("somedb").helloDoc.getShardDistribution()'
```

Ожидаемо документы распределяются между двумя шардами примерно равномерно.
