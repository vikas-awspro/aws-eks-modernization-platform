{
  "widgets": [
    {
      "type": "text", "x": 0, "y": 0, "width": 24, "height": 1,
      "properties": { "markdown": "# EKS Platform — ${environment} (${region})" }
    },
    {
      "type": "metric", "x": 0, "y": 1, "width": 12, "height": 6,
      "properties": {
        "title": "EKS — node CPU + memory",
        "region": "${region}", "view": "timeSeries", "stat": "Average", "period": 300,
        "metrics": [
          [ "ContainerInsights", "node_cpu_utilization",    "ClusterName", "${cluster_name}" ],
          [ ".",                 "node_memory_utilization", ".",           "."               ]
        ]
      }
    },
    {
      "type": "metric", "x": 12, "y": 1, "width": 12, "height": 6,
      "properties": {
        "title": "EKS — pod restarts + failed nodes",
        "region": "${region}", "view": "timeSeries", "stat": "Sum", "period": 300,
        "metrics": [
          [ "ContainerInsights", "pod_number_of_container_restarts", "ClusterName", "${cluster_name}" ],
          [ ".",                 "cluster_failed_node_count",         ".",           ".",              { "yAxis": "right" } ]
        ]
      }
    },
    {
      "type": "metric", "x": 0, "y": 7, "width": 12, "height": 6,
      "properties": {
        "title": "API Gateway — latency p50 / p95 / p99 (ms)",
        "region": "${region}", "view": "timeSeries", "period": 60,
        "metrics": [
          [ "AWS/ApiGateway", "Latency", "ApiId", "${api_gateway_id}", "Stage", "$default", { "stat": "p50" } ],
          [ ".",              ".",       ".",     ".",                 ".",     ".",       { "stat": "p95" } ],
          [ ".",              ".",       ".",     ".",                 ".",     ".",       { "stat": "p99" } ]
        ],
        "annotations": { "horizontal": [
          { "label": "p95 SLO 200ms", "value": 200 },
          { "label": "p99 SLO 500ms", "value": 500 }
        ]}
      }
    },
    {
      "type": "metric", "x": 12, "y": 7, "width": 12, "height": 6,
      "properties": {
        "title": "API Gateway — 4xx / 5xx",
        "region": "${region}", "view": "timeSeries", "stat": "Sum", "period": 60,
        "metrics": [
          [ "AWS/ApiGateway", "4xx", "ApiId", "${api_gateway_id}", "Stage", "$default" ],
          [ ".",              "5xx", ".",     ".",                 ".",     "."         ]
        ]
      }
    },
    {
      "type": "metric", "x": 0, "y": 13, "width": 12, "height": 6,
      "properties": {
        "title": "Aurora Global DB — replica lag (ms)",
        "region": "${region}", "view": "timeSeries", "stat": "Average", "period": 60,
        "metrics": [
          [ "AWS/RDS", "AuroraGlobalDBReplicationLag", "DBClusterIdentifier", "${aurora_cluster_id}" ]
        ],
        "annotations": { "horizontal": [{ "label": "1s threshold", "value": 1000 }] }
      }
    },
    {
      "type": "metric", "x": 12, "y": 13, "width": 12, "height": 6,
      "properties": {
        "title": "X-Ray — service errors + faults",
        "region": "${region}", "view": "timeSeries", "stat": "Sum", "period": 300,
        "metrics": [
          [ { "expression": "SEARCH('{AWS/X-Ray,ServiceName,ServiceType} MetricName=\"ErrorCount\"', 'Sum', 300)", "id": "xerr" } ],
          [ { "expression": "SEARCH('{AWS/X-Ray,ServiceName,ServiceType} MetricName=\"FaultCount\"', 'Sum', 300)", "id": "xflt" } ]
        ]
      }
    }
  ]
}
