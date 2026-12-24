"""Tracing. With an OTLP endpoint configured, every span the service
creates is exported there; without one the tracer is a no-op and nothing
is logged, because a console without a collector is a normal way to run.
"""

from __future__ import annotations

from opentelemetry import trace
from opentelemetry.exporter.otlp.proto.http.trace_exporter import OTLPSpanExporter
from opentelemetry.instrumentation.fastapi import FastAPIInstrumentor
from opentelemetry.instrumentation.httpx import HTTPXClientInstrumentor
from opentelemetry.sdk.resources import Resource
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import BatchSpanProcessor

from .config import Settings

_instrumented = False


def configure(settings: Settings) -> TracerProvider:
    """Install the tracer provider. Returns it, so a caller can flush."""
    resource = Resource.create({"service.name": settings.service_name})
    provider = TracerProvider(resource=resource)
    if settings.otlp_endpoint:
        endpoint = settings.otlp_endpoint.rstrip("/")
        if not endpoint.endswith("/v1/traces"):
            endpoint += "/v1/traces"
        provider.add_span_processor(BatchSpanProcessor(OTLPSpanExporter(endpoint=endpoint)))
    trace.set_tracer_provider(provider)

    global _instrumented
    if not _instrumented:
        HTTPXClientInstrumentor().instrument()
        _instrumented = True
    return provider


def instrument(app) -> None:
    """Trace the app's requests: one server span each."""
    FastAPIInstrumentor().instrument_app(app)
