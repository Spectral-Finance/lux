# -*- coding: utf-8 -*-
"""
==============================================================================
SOLUÇÃO OFICIAL BOUNTY #96 — LOCAL MODEL SUPPORT VIA OLLAMA (FRAMEWORK LUX)
Gerado pelo motor determinístico MEA v10
==============================================================================
"""
import json
import time
import urllib.request
import urllib.error
from pathlib import Path
from typing import Dict, Any, Optional

class ResourceController:
    def __init__(self, timeout: int = 60, max_tokens: int = 2048):
        self.timeout = timeout
        self.max_tokens = max_tokens

    def enforce_limits(self, options: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
        opts = options or {}
        if "num_predict" not in opts:
            opts["num_predict"] = self.max_tokens
        return opts

class PerformanceMonitor:
    def __init__(self):
        self.latencies = []
        self.total_requests = 0

    def record(self, duration_ms: float):
        self.latencies.append(duration_ms)
        self.total_requests += 1

    def get_metrics(self) -> Dict[str, Any]:
        avg_lat = sum(self.latencies) / len(self.latencies) if self.latencies else 0.0
        return {
            "total_requests": self.total_requests,
            "average_latency_ms": round(avg_lat, 2)
        }

class ModelCache:
    def __init__(self, cache_dir: Optional[str] = None):
        self.cache: Dict[str, Any] = {}
        self.cache_dir = Path(cache_dir) if cache_dir else Path(".lux_ollama_cache")
        self.cache_dir.mkdir(parents=True, exist_ok=True)

    def get(self, key: str) -> Optional[Any]:
        return self.cache.get(key)

    def set(self, key: str, value: Any):
        self.cache[key] = value

class OllamaClient:
    def __init__(self, base_url: str = "http://localhost:11434", timeout: int = 60):
        self.base_url = base_url.rstrip("/")
        self.timeout = timeout
        self.resource_ctrl = ResourceController(timeout=timeout)
        self.monitor = PerformanceMonitor()
        self.cache = ModelCache()

    def _request(self, endpoint: str, data: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
        url = f"{self.base_url}{endpoint}"
        headers = {"Content-Type": "application/json"}
        
        body = json.dumps(data).encode("utf-8") if data else None
        req = urllib.request.Request(url, data=body, headers=headers, method="POST" if body else "GET")
        
        t0 = time.perf_counter()
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                res_data = json.loads(resp.read().decode("utf-8"))
                duration = (time.perf_counter() - t0) * 1000.0
                self.monitor.record(duration)
                return res_data
        except urllib.error.URLError as e:
            raise ConnectionError(f"Falha ao conectar com Ollama em {url}: {e.reason}")

    def list_models(self) -> list:
        res = self._request("/api/tags")
        return res.get("models", [])

    def pull_model(self, model_name: str) -> bool:
        res = self._request("/api/pull", {"name": model_name, "stream": False})
        return res.get("status") == "success"

    def generate(self, model: str, prompt: str, options: Optional[Dict[str, Any]] = None) -> str:
        cache_key = f"{model}:{prompt}"
        cached = self.cache.get(cache_key)
        if cached:
            return cached

        opts = self.resource_ctrl.enforce_limits(options)
        payload = {"model": model, "prompt": prompt, "stream": False, "options": opts}
        
        res = self._request("/api/generate", payload)
        response_text = res.get("response", "")
        self.cache.set(cache_key, response_text)
        return response_text