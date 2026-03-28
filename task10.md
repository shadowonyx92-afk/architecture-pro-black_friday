# Задание 10. Миграция части данных в Cassandra

## Цель

Спроектировать перенос части высоконагруженных данных магазина из MongoDB в Cassandra так, чтобы:

- выдерживать высокий write/read throughput;
- упростить горизонтальное масштабирование;
- снизить влияние смены топологии кластера на latency;
- сохранить приемлемый уровень консистентности для разных бизнес-сценариев.

## Почему Cassandra рассматривается для этой задачи

В исходном сценарии MongoDB использовалась с range-based sharding, из-за чего при росте нагрузки и добавлении новых shard возникали задержки на перераспределение данных.

Cassandra здесь интересна по трём причинам:

- leaderless-репликация даёт высокую отказоустойчивость;
- данные изначально распределяются по кластеру равномернее через `partition key`;
- масштабирование не требует полного перераспределения данных в том виде, как это происходит при неудачном shard key в MongoDB.

Но Cassandra не стоит делать универсальной заменой всем данным магазина. Она лучше подходит для заранее известных шаблонов доступа, больших объёмов записи и денормализованных read-моделей.

## Какие данные переносить, а какие нет

### Подходят для Cassandra

#### 1. Каталог и карточки товаров как read-модель

Подходит, потому что:

- очень много чтений;
- высокая геораспределённость;
- данные можно денормализовать под конкретные запросы;
- допустимо иметь несколько таблиц под разные сценарии чтения.

#### 2. История заказов пользователя

Подходит, потому что:

- это последовательность событий и записей, хорошо ложащаяся в append-heavy модель;
- чтения обычно идут по конкретному пользователю или по конкретному заказу;
- Cassandra хорошо работает с заранее известными ключами доступа.

#### 3. Лента событий по заказу

Подходит, потому что:

- события естественно сортируются по времени;
- это сценарий “запись часто, чтение по ключу”;
- удобно хранить timeline заказа в одной partition.

### Не стоит переносить как основной source of truth

#### 1. Проверка остатков перед покупкой и резервирование

Причина:

- здесь очень высокая цена ошибки;
- нужен максимально свежий остаток;
- stale read может привести к продаже недоступного товара.

#### 2. Активные корзины в момент checkout

Причина:

- для корзины важен read-your-writes;
- пользователь ожидает немедленно увидеть изменения;
- в сценарии слияния гостевой и пользовательской корзины требования к консистентности выше, чем выгода от Cassandra.

#### 3. Платёжно-критичный статус заказа как единственный источник истины

Причина:

- Cassandra подходит для distributed read model;
- но единственный источник истины для оплаты, списания и компенсационных операций лучше держать в системе с более жёстким контролем консистентности.

## Выбранные сущности для переноса

В Cassandra предлагается вынести не весь магазин, а конкретные высоконагруженные read/write модели:

- `product_by_id`
- `products_by_category_zone`
- `order_by_id`
- `orders_by_user`
- `order_events_by_order`

Такой подход снижает риск: Cassandra берёт на себя хорошо масштабируемые запросы, а транзакционно-чувствительные сценарии не ломаются.

## Концептуальная модель и ключи

### 1. `product_by_id`

Назначение:

- быстрое получение карточки товара по идентификатору.

Пример таблицы:

```sql
CREATE TABLE product_by_id (
  product_id text,
  sku text,
  name text,
  category_id text,
  zone text,
  price_amount decimal,
  currency text,
  attributes map<text, text>,
  stock_quantity int,
  reserved_quantity int,
  updated_at timestamp,
  PRIMARY KEY ((product_id))
);
```

Ключи:

- `partition key`: `product_id`
- `clustering keys`: нет

Почему так:

- точечное чтение по одному товару;
- равномерное распределение через hash-partitioner Cassandra;
- простая и быстрая lookup-модель.

Риски:

- не подходит для листинга каталога;
- нужна отдельная таблица под запросы по категориям.

### 2. `products_by_category_zone`

Назначение:

- каталог товаров по категории и геозоне;
- фильтрация и сортировка внутри категории;
- высоконагруженный сценарий для storefront.

Пример таблицы:

```sql
CREATE TABLE products_by_category_zone (
  zone text,
  category_id text,
  bucket smallint,
  price_amount decimal,
  product_id text,
  sku text,
  name text,
  currency text,
  is_active boolean,
  updated_at timestamp,
  PRIMARY KEY ((zone, category_id, bucket), price_amount, product_id)
) WITH CLUSTERING ORDER BY (price_amount ASC, product_id ASC);
```

Ключи:

- `partition key`: `(zone, category_id, bucket)`
- `clustering keys`: `price_amount`, `product_id`

Почему так:

- `zone` нужен из-за геораспределённости и локальности каталога;
- `category_id` соответствует основному сценарию чтения;
- `bucket` нужен, чтобы категория вроде `electronics` не превратилась в hot partition;
- `price_amount` в clustering key позволяет читать и сортировать товары по цене внутри partition.

Как работает `bucket`:

- значение рассчитывается заранее, например `hash(product_id) % 16`;
- приложение при чтении популярной категории делает fan-out по нескольким bucket и сливает результат;
- для небольших категорий число bucket можно держать меньшим.

Почему это лучше для hot partitions:

- без `bucket` вся горячая категория могла бы уйти в одну partition;
- с `bucket` нагрузка распределяется по нескольким partition, а при расширении кластера Cassandra переразмещает токены равномернее.

### 3. `order_by_id`

Назначение:

- быстрое чтение конкретного заказа по идентификатору.

Пример таблицы:

```sql
CREATE TABLE order_by_id (
  order_id text,
  user_id text,
  zone text,
  status text,
  total_amount decimal,
  currency text,
  created_at timestamp,
  updated_at timestamp,
  PRIMARY KEY ((order_id))
);
```

Ключи:

- `partition key`: `order_id`
- `clustering keys`: нет

Почему так:

- точечный доступ по заказу должен быть быстрым и равномерно распределённым;
- `order_id` даёт естественный lookup-key;
- partition маленькая и не создаёт hot partition.

### 4. `orders_by_user`

Назначение:

- история заказов пользователя;
- показ последних заказов в личном кабинете.

Пример таблицы:

```sql
CREATE TABLE orders_by_user (
  user_id text,
  created_at timestamp,
  order_id text,
  status text,
  total_amount decimal,
  currency text,
  zone text,
  PRIMARY KEY ((user_id), created_at, order_id)
) WITH CLUSTERING ORDER BY (created_at DESC, order_id ASC);
```

Ключи:

- `partition key`: `user_id`
- `clustering keys`: `created_at`, `order_id`

Почему так:

- все заказы пользователя лежат вместе;
- последние заказы читаются эффективно без full scan;
- clustering по времени даёт правильный порядок истории.

Риски:

- у очень активных пользователей partition может расти;
- для extreme-case клиентов можно ввести time-bucket, например `(user_id, order_month)`.

### 5. `order_events_by_order`

Назначение:

- хранение событий и timeline одного заказа:
  - создан;
  - оплачен;
  - передан в доставку;
  - доставлен;
  - отменён.

Пример таблицы:

```sql
CREATE TABLE order_events_by_order (
  order_id text,
  event_time timestamp,
  event_id timeuuid,
  event_type text,
  payload text,
  PRIMARY KEY ((order_id), event_time, event_id)
) WITH CLUSTERING ORDER BY (event_time DESC, event_id DESC);
```

Ключи:

- `partition key`: `order_id`
- `clustering keys`: `event_time`, `event_id`

Почему так:

- все события одного заказа доступны в одной partition;
- история читается в обратном хронологическом порядке;
- запись новых событий дешёвая и естественная для Cassandra.

## Почему выбранные `partition key` распределяют данные равномерно

### Равномерность распределения

- `product_id` и `order_id` хорошо подходят для равномерного хеш-распределения;
- `user_id` тоже даёт устойчивое распределение для истории заказов;
- для каталога добавлен `bucket`, потому что одной категории недостаточно для равномерности.

### Защита от hot partitions

- для каталога hot partition предотвращается через `(zone, category_id, bucket)`;
- для истории заказов риск ограничен естественным распределением по пользователям;
- для timeline заказа partition локализована на одном заказе и обычно имеет предсказуемый размер.

### Влияние смены топологии кластера

- Cassandra перераспределяет token ranges, а не полагается на range-based бизнес-ключ;
- при добавлении узлов не требуется полное логическое переразбиение категорий или диапазонов времени;
- схемы с `bucket` и hash-распределением лучше переживают рост кластера, чем range-based модель по категории или времени.

## Стратегии обеспечения целостности

В задании нужно оценить три механизма:

- `Hinted Handoff`
- `Read Repair`
- `Anti-Entropy Repair`

### 1. Hinted Handoff

Подходит для:

- `product_by_id`
- `products_by_category_zone`
- `orders_by_user`

Почему:

- эти модели важны, но выдерживают краткосрочную eventual consistency;
- если один узел временно недоступен, подсказки помогают догнать пропущенные записи после его возвращения;
- это снижает вероятность потери обновлений при кратком сбое.

Компромисс:

- улучшает доступность;
- не гарантирует мгновенную консистентность;
- при длительном недоступном узле сам по себе не решает всё.

### 2. Read Repair

Подходит для:

- `product_by_id`
- `order_by_id`
- `orders_by_user`

Почему:

- эти данные часто читаются;
- если чтение обнаруживает расхождение между репликами, его полезно исправить прямо во время read path;
- особенно полезно для популярных карточек товара и часто просматриваемых заказов.

Компромисс:

- улучшает консистентность на популярных записях;
- повышает latency чтения, если исправления происходят часто;
- не заменяет регулярный repair для редко читаемых данных.

### 3. Anti-Entropy Repair

Подходит для:

- всех таблиц;
- особенно для `order_by_id` и `order_events_by_order`.

Почему:

- это базовый механизм долговременного выравнивания реплик;
- критичен для событий заказа и истории, где потеря или расхождение недопустимы надолго;
- нужен даже если есть `Hinted Handoff` и `Read Repair`.

Компромисс:

- создаёт дополнительную нагрузку на кластер;
- требует регулярного расписания и контроля окон обслуживания;
- зато обеспечивает долгосрочную целостность данных.

## Рекомендуемые уровни консистентности

### Для каталога и карточек товаров

- `LOCAL_ONE` или `LOCAL_QUORUM` для чтения, в зависимости от требований к свежести;
- `LOCAL_QUORUM` для записи обновлений цены и доступности read-модели.

Практика:

- browse-сценарии можно читать дешевле;
- при высокой чувствительности к свежести в конкретной геозоне поднимать чтение до `LOCAL_QUORUM`.

### Для заказа и истории заказов

- `LOCAL_QUORUM` на запись;
- `LOCAL_QUORUM` на чтение `order_by_id`;
- для архивной истории `orders_by_user` допустим `LOCAL_ONE`, если UI выдерживает короткий lag.

### Для событий заказа

- `LOCAL_QUORUM` на запись;
- `LOCAL_QUORUM` на чтение, если timeline участвует в пользовательском интерфейсе или внутренних workflow.

## Примеры создания таблиц Cassandra

```sql
CREATE TABLE product_by_id (
  product_id text PRIMARY KEY,
  sku text,
  name text,
  category_id text,
  zone text,
  price_amount decimal,
  currency text,
  attributes map<text, text>,
  stock_quantity int,
  reserved_quantity int,
  updated_at timestamp
);

CREATE TABLE products_by_category_zone (
  zone text,
  category_id text,
  bucket smallint,
  price_amount decimal,
  product_id text,
  sku text,
  name text,
  currency text,
  is_active boolean,
  updated_at timestamp,
  PRIMARY KEY ((zone, category_id, bucket), price_amount, product_id)
) WITH CLUSTERING ORDER BY (price_amount ASC, product_id ASC);

CREATE TABLE order_by_id (
  order_id text PRIMARY KEY,
  user_id text,
  zone text,
  status text,
  total_amount decimal,
  currency text,
  created_at timestamp,
  updated_at timestamp
);

CREATE TABLE orders_by_user (
  user_id text,
  created_at timestamp,
  order_id text,
  status text,
  total_amount decimal,
  currency text,
  zone text,
  PRIMARY KEY ((user_id), created_at, order_id)
) WITH CLUSTERING ORDER BY (created_at DESC, order_id ASC);

CREATE TABLE order_events_by_order (
  order_id text,
  event_time timestamp,
  event_id timeuuid,
  event_type text,
  payload text,
  PRIMARY KEY ((order_id), event_time, event_id)
) WITH CLUSTERING ORDER BY (event_time DESC, event_id DESC);
```

## Итог

Оптимальная стратегия миграции не в том, чтобы перенести в Cassandra всё подряд, а в том, чтобы вынести туда те модели, где она действительно сильна:

- read-heavy каталог;
- распределённые карточки товаров;
- история заказов;
- event timeline заказа.

При этом:

- критичные проверки остатков перед покупкой;
- активная корзина в checkout;
- платёжно-чувствительный источник истины

лучше не делать единственным источником данных в Cassandra.

Главный архитектурный смысл такой:

- MongoDB или другая транзакционно-более-строгая система остаётся источником истины для чувствительных операций;
- Cassandra берёт на себя масштабируемые распределённые read/write модели;
- правильный `partition key`, bucket для горячих категорий и регулярный repair позволяют избежать hot partition и сохранить устойчивость при росте кластера.
