# mongo-sharding-repl

## Как запустить стенд

Если нужно начать с нуля, удалите старые контейнеры и тома:

```bash
docker compose down -v
```

Поднимите MongoDB-сервисы:

```bash
docker compose up -d configsvr shard1_1 shard1_2 shard1_3 shard2_1 shard2_2 shard2_3 mongos
```

Проверьте, что контейнеры запустились:

```bash
docker compose ps
```

## Инициализация репликации и шардинга

Запустите скрипт инициализации:

```bash
./scripts/init-sharding.sh
```

Скрипт:

- инициализирует `config_server`;
- инициализирует replica set `shard1` из трёх узлов:
  - `shard1_1:27018`
  - `shard1_2:27028`
  - `shard1_3:27038`
- инициализирует replica set `shard2` из трёх узлов:
  - `shard2_1:27019`
  - `shard2_2:27029`
  - `shard2_3:27039`
- добавляет оба shard replica set в `mongos`;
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

### Проверка распределения данных по шардам

```bash
docker compose exec -T mongos mongosh --port 27020 --quiet --eval 'db.getSiblingDB("somedb").helloDoc.getShardDistribution()'
```

Пример результата:

```text
Shard shard1 ... docs: 492
Shard shard2 ... docs: 508
Totals ... docs: 1000
```

### Проверка replica set для первого шарда

```bash
docker compose exec -T shard1_1 mongosh --port 27018 --quiet --eval 'rs.status().members.map(m => ({name: m.name, stateStr: m.stateStr}))'
```

Ожидаемо:

- `PRIMARY` может быть на любом из трёх узлов;
- один узел в состоянии `PRIMARY`
- два узла в состоянии `SECONDARY`

### Проверка replica set для второго шарда

```bash
docker compose exec -T shard2_1 mongosh --port 27019 --quiet --eval 'rs.status().members.map(m => ({name: m.name, stateStr: m.stateStr}))'
```

Ожидаемо:

- `PRIMARY` может быть на любом из трёх узлов;
- один узел в состоянии `PRIMARY`
- два узла в состоянии `SECONDARY`

## Используемые внешние порты

Проект использует отдельные внешние порты, чтобы его можно было запускать одновременно с `mongo-sharding`:

- `configsvr`: `27117 -> 27017`
- `shard1_1`: `27118 -> 27018`
- `shard1_2`: `27128 -> 27028`
- `shard1_3`: `27138 -> 27038`
- `shard2_1`: `27119 -> 27019`
- `shard2_2`: `27129 -> 27029`
- `shard2_3`: `27139 -> 27039`
- `mongos`: `27120 -> 27020`
