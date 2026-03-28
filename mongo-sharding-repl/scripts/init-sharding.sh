#!/bin/bash

set -euo pipefail

echo "Initializing config replica set..."
docker compose exec -T configsvr mongosh --port 27017 <<'EOF'
rs.initiate({
  _id: "config_server",
  configsvr: true,
  members: [
    { _id: 0, host: "configsvr:27017" }
  ]
})
EOF

echo "Initializing shard1 replica set..."
docker compose exec -T shard1_1 mongosh --port 27018 <<'EOF'
rs.initiate({
  _id: "shard1",
  members: [
    { _id: 0, host: "shard1_1:27018" },
    { _id: 1, host: "shard1_2:27028" },
    { _id: 2, host: "shard1_3:27038" }
  ]
})
EOF

echo "Initializing shard2 replica set..."
docker compose exec -T shard2_1 mongosh --port 27019 <<'EOF'
rs.initiate({
  _id: "shard2",
  members: [
    { _id: 0, host: "shard2_1:27019" },
    { _id: 1, host: "shard2_2:27029" },
    { _id: 2, host: "shard2_3:27039" }
  ]
})
EOF

sleep 5

echo "Adding shards to the cluster..."
docker compose exec -T mongos mongosh --port 27020 <<'EOF'
sh.addShard("shard1/shard1_1:27018,shard1_2:27028,shard1_3:27038")
sh.addShard("shard2/shard2_1:27019,shard2_2:27029,shard2_3:27039")
sh.enableSharding("somedb")
sh.shardCollection("somedb.helloDoc", { name: "hashed" })
EOF

echo "Sharding initialized."
