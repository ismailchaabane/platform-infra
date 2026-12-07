#!/usr/bin/env python3
"""Generate the Grafana dashboards (JSON) that live in git.

    python3 scripts/gen-dashboards.py

Writes clusters/prod/platform/monitoring/manifests/dashboards/*.json. Kustomize turns each file
into a ConfigMap labelled grafana_dashboard=1, and Grafana's sidecar loads it. The JSON is the
source of truth that ArgoCD deploys; this script only keeps it consistent and reviewable.
Edits made in the Grafana UI are lost on restart (no persistence): change this file instead.
"""

import json
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "clusters/prod/platform/monitoring/manifests/dashboards"
DS = {"type": "prometheus", "uid": "prometheus"}
SVC = 'service="ai-service-ai-service-http@kubernetes"'  # Traefik's name for the ai-service backend
NS = 'namespace="ai-service"'


class Board:
    def __init__(self, uid, title, description, tags):
        self.uid, self.title, self.description, self.tags = uid, title, description, tags
        self.panels, self.y, self.next_id = [], 0, 1

    def _add(self, panel, w, h, x):
        panel.update(id=self.next_id, datasource=DS, gridPos={"h": h, "w": w, "x": x, "y": self.y})
        self.next_id += 1
        self.panels.append(panel)

    def row(self, title):
        self.panels.append({"type": "row", "title": title, "id": self.next_id, "collapsed": False,
                            "gridPos": {"h": 1, "w": 24, "x": 0, "y": self.y}, "panels": []})
        self.next_id += 1
        self.y += 1

    def line(self, panels, h=8):
        """Lay out panels side by side; widths must sum to <= 24."""
        x = 0
        for panel, w in panels:
            self._add(panel, w, h, x)
            x += w
        self.y += h

    def json(self):
        return {
            "uid": self.uid, "title": self.title, "description": self.description, "tags": self.tags,
            "editable": True, "schemaVersion": 39, "version": 1, "refresh": "30s",
            "time": {"from": "now-6h", "to": "now"}, "timezone": "browser",
            "annotations": {"list": [{"builtIn": 1, "datasource": {"type": "grafana", "uid": "-- Grafana --"},
                                      "enable": True, "hide": True, "name": "Annotations & Alerts", "type": "dashboard"}]},
            "templating": {"list": []},
            "links": [{"title": "Runbook", "type": "link", "targetBlank": True,
                       "url": "https://github.com/ismailchaabane/platform-infra/blob/main/docs/runbook.md"},
                      {"title": "SLOs", "type": "link", "targetBlank": True,
                       "url": "https://github.com/ismailchaabane/platform-infra/blob/main/docs/slo.md"}],
            "panels": self.panels,
        }


def t(expr, legend="", instant=False):
    return {"refId": "ABCDEFGHIJ"[0], "expr": expr, "legendFormat": legend, "range": not instant, "instant": instant}


def targets(*ts):
    out = []
    for i, x in enumerate(ts):
        x = dict(x)
        x["refId"] = "ABCDEFGHIJ"[i]
        out.append(x)
    return out


def thresholds(*steps):
    """steps: (value or None, color)"""
    return {"mode": "absolute", "steps": [{"value": v, "color": c} for v, c in steps]}


def stat(title, expr, unit, th, decimals=None, desc=""):
    d = {"unit": unit, "thresholds": th, "color": {"mode": "thresholds"}}
    if decimals is not None:
        d["decimals"] = decimals
    return {"type": "stat", "title": title, "description": desc, "targets": targets(t(expr, instant=True)),
            "fieldConfig": {"defaults": d, "overrides": []},
            "options": {"reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
                        "colorMode": "value", "graphMode": "none", "textMode": "value", "justifyMode": "center"}}


def gauge(title, expr, th, desc=""):
    return {"type": "gauge", "title": title, "description": desc, "targets": targets(t(expr, instant=True)),
            "fieldConfig": {"defaults": {"unit": "percentunit", "min": 0, "max": 1, "decimals": 1,
                                         "thresholds": th, "color": {"mode": "thresholds"}}, "overrides": []},
            "options": {"reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
                        "showThresholdMarkers": True}}


def ts(title, tgts, unit, desc="", stack=False, th=None, minv=None, maxv=None, draw_th=False, softmax=None):
    custom = {"drawStyle": "line", "lineWidth": 2, "fillOpacity": 10, "showPoints": "never",
              "spanNulls": True, "stacking": {"mode": "normal" if stack else "none", "group": "A"}}
    if draw_th:
        custom["thresholdsStyle"] = {"mode": "dashed"}
    if softmax is not None:
        custom["axisSoftMax"] = softmax  # axis grows past this only if the data does
    d = {"unit": unit, "custom": custom, "color": {"mode": "palette-classic"}}
    if th:
        d["thresholds"] = th
    if minv is not None:
        d["min"] = minv
    if maxv is not None:
        d["max"] = maxv
    return {"type": "timeseries", "title": title, "description": desc, "targets": targets(*tgts),
            "fieldConfig": {"defaults": d, "overrides": []},
            "options": {"legend": {"displayMode": "list", "placement": "bottom", "showLegend": True},
                        "tooltip": {"mode": "multi", "sort": "desc"}}}


def table(title, expr, desc=""):
    return {"type": "table", "title": title, "description": desc,
            "targets": [{"refId": "A", "expr": expr, "instant": True, "range": False, "format": "table"}],
            "fieldConfig": {"defaults": {}, "overrides": []},
            "transformations": [{"id": "organize", "options": {"excludeByName": {"Time": True},
                                                               "renameByName": {"Value": "restarts (1h)"}}}],
            "options": {"showHeader": True, "sortBy": [{"displayName": "restarts (1h)", "desc": True}]}}


GOOD_RED = thresholds((None, "red"), (0.995, "green"))
BUDGET = thresholds((None, "red"), (0.25, "orange"), (0.5, "green"))


def ai_service():
    b = Board("ai-service", "AI service", "Traffic, errors, latency and resources of ai-service. "
              "Edge numbers come from Traefik (what users see); app numbers from the service's own /metrics.",
              ["ai-service", "platform"])
    b.row("Now")
    b.line([
        (stat("Requests/s (edge)", f"sum(rate(traefik_service_requests_total{{{SVC}}}[5m]))", "reqps",
              thresholds((None, "blue")), 2), 6),
        (stat("5xx ratio (5m)", f"(sum(rate(traefik_service_requests_total{{{SVC},code=~\"5..\"}}[5m])) or vector(0))"
              f" / sum(rate(traefik_service_requests_total{{{SVC}}}[5m]))", "percentunit",
              thresholds((None, "green"), (0.005, "orange"), (0.05, "red")), 2), 6),
        (stat("p95 latency (edge, 5m)", f"histogram_quantile(0.95, sum by (le) (rate(traefik_service_request_duration_seconds_bucket{{{SVC}}}[5m])))",
              "s", thresholds((None, "green"), (0.3, "orange"), (0.5, "red")), 3), 6),
        (stat("Ready pods", f"sum(kube_deployment_status_replicas_available{{{NS},deployment=\"ai-service\"}})", "none",
              thresholds((None, "red"), (1, "orange"), (2, "green"))), 6),
    ], h=4)
    b.row("Traffic & errors")
    b.line([
        (ts("Requests/s by status code (edge)",
            [t(f"sum by (code) (rate(traefik_service_requests_total{{{SVC}}}[2m]))", "{{code}}")], "reqps", stack=True), 12),
        (ts("Requests/s by path (app)",
            [t(f"sum by (path, status) (rate(http_requests_total{{{NS}}}[2m]))", "{{path}} {{status}}")], "reqps",
            "Counted inside the app. Includes kubelet probes (/health, /ready) that don't go through Traefik."), 12),
    ])
    b.line([
        (ts("5xx error ratio (edge)",
            [t(f"(sum(rate(traefik_service_requests_total{{{SVC},code=~\"5..\"}}[5m])) or vector(0))"
               f" / sum(rate(traefik_service_requests_total{{{SVC}}}[5m]))", "5xx ratio")], "percentunit",
            "Dashed line: the SLO limit (0.5%).", th=thresholds((None, "green"), (0.005, "red")), minv=0, draw_th=True, softmax=0.01), 24),
    ])
    b.row("Latency")
    q = lambda p, src: (f"histogram_quantile({p}, sum by (le) (rate(traefik_service_request_duration_seconds_bucket{{{SVC}}}[5m])))"
                        if src == "edge" else
                        f"histogram_quantile({p}, sum by (le) (rate(http_request_duration_seconds_bucket{{{NS},path!~\"/health|/ready\"}}[5m])))")
    b.line([
        (ts("Latency p50 / p95 / p99 (edge)", [t(q(0.5, "edge"), "p50"), t(q(0.95, "edge"), "p95"), t(q(0.99, "edge"), "p99")], "s",
            "Measured by Traefik, includes network to the pod. Dashed line: 500 ms SLO threshold.",
            th=thresholds((None, "green"), (0.5, "red")), minv=0, draw_th=True), 12),
        (ts("Latency p50 / p95 / p99 (app, API paths)", [t(q(0.5, "app"), "p50"), t(q(0.95, "app"), "p95"), t(q(0.99, "app"), "p99")], "s",
            "Time spent inside the app (probe paths excluded).", minv=0), 12),
    ])
    b.row("Resources")
    b.line([
        (ts("Memory (working set) per pod",
            [t(f"sum by (pod) (container_memory_working_set_bytes{{{NS},container=\"ai-service\"}})", "{{pod}}"),
             t(f"max(kube_pod_container_resource_limits{{{NS},container=\"ai-service\",resource=\"memory\"}})", "limit")], "bytes", minv=0), 8),
        (ts("CPU per pod",
            [t(f"sum by (pod) (rate(container_cpu_usage_seconds_total{{{NS},container=\"ai-service\"}}[5m]))", "{{pod}}")], "cores", minv=0), 8),
        (ts("Container restarts (increase, 1h)",
            [t(f"sum by (pod) (increase(kube_pod_container_status_restarts_total{{{NS}}}[1h]))", "{{pod}}")], "none", minv=0), 8),
    ])
    return b


def cluster():
    b = Board("platform-cluster", "Platform cluster", "Nodes, pods and storage of the k3s cluster "
              "(k3s-server: regular VM; k3s-agent: Spot VM, can be evicted).", ["platform", "cluster"])
    node_up = 'kube_node_status_condition{condition="Ready",status="true"}'
    b.row("Now")
    b.line([
        (stat("Nodes Ready", f"sum({node_up})", "none", thresholds((None, "red"), (1, "orange"), (2, "green"))), 6),
        (stat("Pods not Running/Succeeded", 'sum(kube_pod_status_phase{phase=~"Pending|Failed|Unknown"}) or vector(0)', "none",
              thresholds((None, "green"), (1, "orange"), (3, "red"))), 6),
        (stat("Restarts (1h, all pods)", "sum(increase(kube_pod_container_status_restarts_total[1h])) or vector(0)", "none",
              thresholds((None, "green"), (1, "orange"), (5, "red")), 0), 6),
        (stat("Firing alerts (platform)", 'count(ALERTS{alertstate="firing",owner="platform"}) or vector(0)', "none",
              thresholds((None, "green"), (1, "red"))), 6),
    ], h=4)
    b.row("Nodes")
    b.line([
        (ts("CPU used", [t('1 - avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[5m]))', "{{instance}}")],
            "percentunit", minv=0, maxv=1), 8),
        (ts("Memory used", [t("1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes", "{{instance}}")],
            "percentunit", minv=0, maxv=1), 8),
        (ts("Root disk used", [t('1 - node_filesystem_avail_bytes{mountpoint="/",fstype!~"tmpfs|overlay"}'
                                 ' / node_filesystem_size_bytes{mountpoint="/",fstype!~"tmpfs|overlay"}', "{{instance}}")],
            "percentunit", "Dashed line: alert threshold (80%).", th=thresholds((None, "green"), (0.8, "red")),
            minv=0, maxv=1, draw_th=True), 8),
    ])
    b.line([
        (ts("Network received", [t('sum by (instance) (rate(node_network_receive_bytes_total{device!~"lo|veth.*|cni.*|flannel.*"}[5m]))', "{{instance}}")],
            "Bps", minv=0), 8),
        (ts("Network sent", [t('sum by (instance) (rate(node_network_transmit_bytes_total{device!~"lo|veth.*|cni.*|flannel.*"}[5m]))', "{{instance}}")],
            "Bps", minv=0), 8),
        (ts("Pods per node", [t("count by (node) (kube_pod_info)", "{{node}}")], "none", minv=0), 8),
    ])
    b.row("Pods")
    b.line([
        (ts("Container restarts by namespace (increase, 15m)",
            [t("sum by (namespace) (increase(kube_pod_container_status_restarts_total[15m])) > 0", "{{namespace}}")], "none", minv=0), 12),
        (table("Pods that restarted in the last hour",
               "sort_desc(sum by (namespace, pod) (increase(kube_pod_container_status_restarts_total[1h])) > 0)"), 12),
    ])
    b.line([
        (ts("Memory by namespace", [t('sum by (namespace) (container_memory_working_set_bytes{container!="",container!="POD"})', "{{namespace}}")],
            "bytes", stack=True, minv=0), 12),
        (ts("CPU by namespace", [t('sum by (namespace) (rate(container_cpu_usage_seconds_total{container!="",container!="POD"}[5m]))', "{{namespace}}")],
            "cores", stack=True, minv=0), 12),
    ])
    b.row("Storage")
    b.line([
        (ts("Prometheus volume used (10Gi PVC)",
            [t('(prometheus_tsdb_storage_blocks_bytes{namespace="monitoring"} + prometheus_tsdb_wal_storage_size_bytes{namespace="monitoring"})'
               ' / (10 * 1024 * 1024 * 1024)', "prometheus-db")], "percentunit",
            "local-path volumes are plain directories: kubelet reports the whole node disk for them, not the PVC. "
            "So the PVC fill level is computed from Prometheus' own TSDB size against the 10Gi request.",
            th=thresholds((None, "green"), (0.8, "red")), minv=0, maxv=1, draw_th=True), 12),
        (ts("PVC used (kubelet volume stats)",
            [t('max by (namespace, persistentvolumeclaim) (kubelet_volume_stats_used_bytes{job="kubelet"}'
               ' / kubelet_volume_stats_capacity_bytes{job="kubelet"})', "{{namespace}}/{{persistentvolumeclaim}}")],
            "percentunit", "For local-path PVCs this is the node disk they live on (capacity = the whole disk), "
            "so it tracks Root disk used. Real per-PVC numbers only for CSI volumes. job=kubelet only: k3s' apiserver "
            "endpoint exposes the same kubelet metrics again.",
            th=thresholds((None, "green"), (0.8, "red")), minv=0, maxv=1, draw_th=True), 12),
    ])
    b.line([
        (ts("TLS certificates: days until expiry",
            [t("(certmanager_certificate_expiration_timestamp_seconds - time()) / 86400", "{{namespace}}/{{name}}")], "d",
            "cert-manager renews at 30 days left; the alert fires under 14.", th=thresholds((None, "red"), (14, "green")),
            minv=0, draw_th=True), 24),
    ])
    return b


def slo():
    b = Board("ai-service-slo", "AI service SLOs", "Availability 99.5% non-5xx and latency 95% < 500 ms, over 30 days "
              "(see docs/slo.md). The 30-day window only covers data since Prometheus was installed.", ["ai-service", "slo"])
    b.row("Availability: 99.5% of requests are not 5xx (30 days)")
    b.line([
        (stat("Availability (30d)", "ai_service:slo_availability:ratio_rate30d", "percentunit", GOOD_RED, 3,
              "Share of non-5xx requests at the edge over the last 30 days. Target: 99.5%."), 6),
        (gauge("Error budget remaining", "ai_service:slo_availability:error_budget_remaining", BUDGET,
               "100% = no errors yet; 0% = the 0.5% budget is spent; negative = SLO broken."), 6),
        (stat("Burn rate (1h)", "ai_service:slo_errors:ratio_rate1h / 0.005", "x",
              thresholds((None, "green"), (1, "orange"), (14.4, "red")), 2,
              "1x = spending exactly the whole budget in 30 days. Page at 14.4x over 1h."), 6),
        (stat("Burn rate (6h)", "ai_service:slo_errors:ratio_rate6h / 0.005", "x",
              thresholds((None, "green"), (1, "orange"), (6, "red")), 2, "Page at 6x over 6h."), 6),
    ], h=6)
    b.line([
        (ts("Availability burn rate", [t("ai_service:slo_errors:ratio_rate5m / 0.005", "5m"),
                                        t("ai_service:slo_errors:ratio_rate1h / 0.005", "1h"),
                                        t("ai_service:slo_errors:ratio_rate6h / 0.005", "6h"),
                                        t("ai_service:slo_errors:ratio_rate1d / 0.005", "1d")], "x",
            "Dashed lines: 1x (budget lasts exactly 30 days) and 14.4x (fast-burn page).",
            th=thresholds((None, "green"), (1, "orange"), (14.4, "red")), minv=0, draw_th=True, softmax=20), 12),
        (ts("Availability error budget remaining", [t("ai_service:slo_availability:error_budget_remaining", "budget left")],
            "percentunit", th=thresholds((None, "red"), (0, "green")), draw_th=True, maxv=1), 12),
    ])
    b.row("Latency: 95% of requests are served in under 500 ms (30 days)")
    b.line([
        (stat("Requests under 500 ms (30d)", "1 - ai_service:slo_latency_slow:ratio_rate30d", "percentunit",
              thresholds((None, "red"), (0.95, "green")), 2, "Target: 95%."), 6),
        (gauge("Latency budget remaining", "ai_service:slo_latency:error_budget_remaining", BUDGET), 6),
        (stat("Latency burn rate (1h)", "ai_service:slo_latency_slow:ratio_rate1h / 0.05", "x",
              thresholds((None, "green"), (1, "orange"), (14.4, "red")), 2), 6),
        (stat("Latency burn rate (6h)", "ai_service:slo_latency_slow:ratio_rate6h / 0.05", "x",
              thresholds((None, "green"), (1, "orange"), (6, "red")), 2), 6),
    ], h=6)
    b.line([
        (ts("Latency burn rate", [t("ai_service:slo_latency_slow:ratio_rate5m / 0.05", "5m"),
                                   t("ai_service:slo_latency_slow:ratio_rate1h / 0.05", "1h"),
                                   t("ai_service:slo_latency_slow:ratio_rate6h / 0.05", "6h"),
                                   t("ai_service:slo_latency_slow:ratio_rate1d / 0.05", "1d")], "x",
            th=thresholds((None, "green"), (1, "orange"), (14.4, "red")), minv=0, draw_th=True, softmax=20), 12),
        (ts("Latency budget remaining", [t("ai_service:slo_latency:error_budget_remaining", "budget left")],
            "percentunit", th=thresholds((None, "red"), (0, "green")), draw_th=True, maxv=1), 12),
    ])
    b.row("SLO alerts")
    b.line([
        (ts("Firing SLO alerts", [t('sum by (alertname) (ALERTS{alertstate="firing",alertname=~"AIService.*"})', "{{alertname}}")],
            "none", minv=0), 24),
    ], h=6)
    return b


def model():
    b = Board("ai-model", "AI model (phishing URL detector)",
              "The model in production: which version, how fresh, what it answers, how fast, and drift signals. "
              "Model card: ai-service/docs/model-card.md.", ["ai-service", "ml"])
    P = 'path="/predict"'
    NOLT = 'source!="load-test"'
    b.row("Model in production")
    b.line([
        (stat("Served version", f"max(ai_service_model_version{{{NS}}})", "none", thresholds((None, "red"), (1, "green")), 0,
              "Registry version behind the 'champion' alias. 0 = no model."), 4),
        (stat("Pods on different versions", f"count(count_values(\"v\", ai_service_model_version{{{NS}}}))", "none",
              thresholds((None, "green"), (2, "orange")), 0, "1 = all pods agree."), 4),
        (stat("Model age", f"time() - max(ai_service_model_created_timestamp_seconds{{{NS}}} > 0)", "s",
              thresholds((None, "green"), (8 * 86400, "orange"), (15 * 86400, "red")), 1,
              "Since the served version was registered (weekly retraining; alert at 15 days)."), 4),
        (stat("Predictions/s", f"sum(rate(ai_service_predictions_total{{{NS}}}[5m]))", "reqps",
              thresholds((None, "blue")), 2), 4),
        (stat("Phishing share (1h)", f"sum(rate(ai_service_predictions_total{{{NS},{NOLT},verdict=\"phishing\"}}[1h]))"
              f" / sum(rate(ai_service_predictions_total{{{NS},{NOLT}}}[1h]))", "percentunit", thresholds((None, "blue")), 1,
              "Load tests excluded (X-Traffic-Source: load-test)."), 4),
        (stat("/predict under 100 ms (30d)", "1 - ai_model:predict_slow:ratio_rate30d", "percentunit",
              thresholds((None, "red"), (0.99, "green")), 2, "Prediction SLO: 99%."), 4),
    ], h=4)
    b.row("Answers")
    b.line([
        (ts("Predictions/s by verdict, reason and source", [t(f"sum by (verdict, reason, source) (rate(ai_service_predictions_total{{{NS}}}[5m]))",
            "{{verdict}} ({{reason}}, {{source}})"),
            t(f"sum(rate(ai_service_model_errors_total{{{NS}}}[5m]))", "model errors")], "reqps",
            "reason = model, or allowlist (known popular site, model not consulted). source = user, canary (k6 generator) "
            "or load-test (excluded from drift signals).", stack=True), 12),
        (ts("Phishing share: 6 h vs. 7 days", [t("ai_model:phishing_share:ratio_rate6h", "6h"),
                                               t("ai_model:phishing_share:ratio_rate7d", "7d")], "percentunit",
            "Drift alert when the 6 h share is > 2x or < 0.5x the 7-day share (with > 500 predictions).", minv=0), 12),
    ])
    b.line([
        (ts("Canary known answers (model-scored)",
            [t(f"sum by (expected, verdict) (rate(ai_service_canary_predictions_total{{{NS},reason=\"model\"}}[5m]))",
               "expected {{expected}} -> {{verdict}}"),
             t("ai_model:canary_wrong:ratio_rate15m", "wrong share (15m)")], "none",
            "k6 canary URLs with a known right answer. Wrong share > 20% fires AIModelCanaryWrong (normal: 0).", minv=0), 24),
    ])
    b.line([
        (ts("Score distribution (model-scored URLs)",
            [t(f"sum by (le) (increase(ai_service_prediction_score_bucket{{{NS}}}[1h]))", "{{le}}")], "none",
            "Cumulative histogram buckets over 1 h. A shift of mass between buckets = input or model drift.", minv=0), 12),
        (ts("Mean score (model-scored URLs)",
            [t(f"sum(rate(ai_service_prediction_score_sum{{{NS}}}[30m])) / sum(rate(ai_service_prediction_score_count{{{NS}}}[30m]))",
               "mean score")], "none", minv=0, maxv=1), 12),
    ])
    b.row("Speed")
    iq = lambda p: f"histogram_quantile({p}, sum by (le) (rate(ai_service_inference_seconds_bucket{{{NS}}}[5m])))"
    pq = lambda p: f"histogram_quantile({p}, sum by (le) (rate(http_request_duration_seconds_bucket{{{NS},{P}}}[5m])))"
    b.line([
        (ts("Inference time p50 / p99 (model only)", [t(iq(0.5), "p50"), t(iq(0.99), "p99")], "s",
            "Dashed: 20 ms, the promotion gate limit.", th=thresholds((None, "green"), (0.02, "red")), minv=0, draw_th=True), 12),
        (ts("/predict latency p50 / p95 / p99 (app)", [t(pq(0.5), "p50"), t(pq(0.95), "p95"), t(pq(0.99), "p99")], "s",
            "Dashed: 100 ms, the prediction SLO threshold.", th=thresholds((None, "green"), (0.1, "red")), minv=0, draw_th=True), 12),
    ])
    b.row("Registry & scaling")
    b.line([
        (ts("Registry polls and model loads", [t(f"sum by (result) (increase(ai_service_model_polls_total{{{NS}}}[15m]))", "poll {{result}}"),
                                               t(f"sum by (result) (increase(ai_service_model_loads_total{{{NS}}}[15m]))", "load {{result}}")],
            "none", "Pods poll MLflow every 5 min; a load happens only when the champion changes.", minv=0), 12),
        (ts("Replicas (HPA)", [t(f"kube_horizontalpodautoscaler_status_current_replicas{{{NS}}}", "current"),
                               t(f"kube_horizontalpodautoscaler_status_desired_replicas{{{NS}}}", "desired"),
                               t(f"kube_horizontalpodautoscaler_spec_max_replicas{{{NS}}}", "max")], "none", minv=0), 12),
    ])
    b.row("Model alerts")
    b.line([
        (ts("Firing model alerts", [t('sum by (alertname) (ALERTS{alertstate="firing",alertname=~"AIModel.*"})', "{{alertname}}")],
            "none", minv=0), 24),
    ], h=6)
    return b


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    for board in (ai_service(), cluster(), slo(), model()):
        path = OUT / f"{board.uid}.json"
        path.write_text(json.dumps(board.json(), indent=2) + "\n")
        print(f"wrote {path.relative_to(OUT.parents[5])} ({len(board.panels)} panels)")


if __name__ == "__main__":
    main()
