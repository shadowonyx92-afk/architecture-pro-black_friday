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
docker compose exec -T shard1 mongosh --port 27018 <<'EOF'
rs.initiate({
  _id: "shard1",
  members: [
    { _id: 0, host: "shard1:27018" }
  ]
})
EOF

echo "Initializing shard2 replica set..."
docker compose exec -T shard2 mongosh --port 27019 <<'EOF'
rs.initiate({
  _id: "shard2",
  members: [
    { _id: 1, host: "shard2:27019" }
  ]
})
EOF

sleep 5

echo "Adding shards to the cluster..."
docker compose exec -T mongos mongosh --port 27020 <<'EOF'
sh.addShard("shard1/shard1:27018")
sh.addShard("shard2/shard2:27019")
sh.enableSharding("somedb")
sh.shardCollection("somedb.helloDoc", { name: "hashed" })
EOF

echo "Sharding initialized."
