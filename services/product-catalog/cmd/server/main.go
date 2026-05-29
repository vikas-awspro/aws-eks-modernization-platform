// product-catalog — reference microservice for the platform.
// Demonstrates the standard service shape every team consumes:
//   - DynamoDB via SDK v2 with IRSA credentials (no static keys)
//   - OpenTelemetry tracing exported to the sidecar OTEL collector
//   - Prometheus metrics on :9090 /metrics
//   - /healthz (always 200 once started) + /readyz (depends on DynamoDB ping)
//   - Structured JSON logs to stdout
//   - Graceful shutdown on SIGTERM
package main

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/prometheus/client_golang/prometheus/promhttp"
	"go.opentelemetry.io/contrib/instrumentation/net/http/otelhttp"

	"github.com/vikas-awspro/aws-eks-modernization-platform/services/product-catalog/internal/catalog"
	"github.com/vikas-awspro/aws-eks-modernization-platform/services/product-catalog/internal/telemetry"
)

func main() {
	log := slog.New(slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{Level: slog.LevelInfo}))
	slog.SetDefault(log)

	tableName := mustEnv("DYNAMO_TABLE")
	httpPort := envOr("HTTP_PORT", "8080")
	metricsPort := envOr("METRICS_PORT", "9090")

	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer cancel()

	// OTEL tracer — exports to the OTEL collector sidecar (localhost:4317).
	shutdownTracer, err := telemetry.SetupTracing(ctx, "product-catalog")
	if err != nil {
		log.Error("failed to set up tracing", "err", err)
		os.Exit(1)
	}
	defer func() { _ = shutdownTracer(context.Background()) }()

	store, err := catalog.NewDynamoStore(ctx, tableName)
	if err != nil {
		log.Error("dynamo init failed", "err", err)
		os.Exit(1)
	}

	// Readiness gate flips to true after the first successful DynamoDB ping.
	var ready atomic.Bool
	go func() {
		ticker := time.NewTicker(5 * time.Second)
		defer ticker.Stop()
		for {
			if err := store.Ping(ctx); err == nil {
				if !ready.Load() {
					ready.Store(true)
					log.Info("ready", "table", tableName)
				}
			} else if ready.Load() {
				log.Warn("dynamo ping failed", "err", err)
			}
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
			}
		}
	}()

	// HTTP handlers
	mux := http.NewServeMux()
	mux.Handle("GET /products/{id}", otelhttp.NewHandler(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		id := r.PathValue("id")
		product, err := store.Get(r.Context(), id)
		if err != nil {
			if errors.Is(err, catalog.ErrNotFound) {
				writeJSON(w, http.StatusNotFound, map[string]string{"error": "not_found", "id": id})
				return
			}
			log.Error("get failed", "id", id, "err", err)
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "internal"})
			return
		}
		writeJSON(w, http.StatusOK, product)
	}), "get_product"))

	mux.Handle("PUT /products/{id}", otelhttp.NewHandler(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var p catalog.Product
		if err := json.NewDecoder(r.Body).Decode(&p); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid_json"})
			return
		}
		p.ProductID = r.PathValue("id")
		if err := store.Put(r.Context(), p); err != nil {
			log.Error("put failed", "id", p.ProductID, "err", err)
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "internal"})
			return
		}
		writeJSON(w, http.StatusOK, p)
	}), "put_product"))

	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusOK) })
	mux.HandleFunc("GET /readyz", func(w http.ResponseWriter, _ *http.Request) {
		if ready.Load() {
			w.WriteHeader(http.StatusOK)
			return
		}
		w.WriteHeader(http.StatusServiceUnavailable)
	})

	// Metrics on a separate port so business traffic doesn't share with scraping.
	metricsMux := http.NewServeMux()
	metricsMux.Handle("/metrics", promhttp.Handler())

	appSrv := &http.Server{Addr: ":" + httpPort, Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	metricsSrv := &http.Server{Addr: ":" + metricsPort, Handler: metricsMux, ReadHeaderTimeout: 5 * time.Second}

	go func() {
		log.Info("http listening", "port", httpPort)
		if err := appSrv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			log.Error("http server", "err", err)
			cancel()
		}
	}()
	go func() {
		log.Info("metrics listening", "port", metricsPort)
		if err := metricsSrv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			log.Error("metrics server", "err", err)
		}
	}()

	<-ctx.Done()
	log.Info("shutdown signal received — draining for 25s")

	drain, drainCancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer drainCancel()
	_ = appSrv.Shutdown(drain)
	_ = metricsSrv.Shutdown(drain)
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func mustEnv(k string) string {
	v := os.Getenv(k)
	if v == "" {
		slog.Error("missing env var", "key", k)
		os.Exit(1)
	}
	return v
}

func envOr(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}
