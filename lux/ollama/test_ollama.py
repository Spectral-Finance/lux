# -*- coding: utf-8 -*-
"""
Integration Tests for Lux Ollama Integration (Bounty #96).
"""
import unittest
import json
from unittest.mock import patch, MagicMock
from ollama_client import OllamaClient, ResourceController, PerformanceMonitor, ModelCache

class TestOllamaIntegration(unittest.TestCase):
    def setUp(self):
        self.client = OllamaClient(base_url="http://localhost:11434")

    def test_resource_controller(self):
        rc = ResourceController(max_tokens=500)
        opts = rc.enforce_limits({"temperature": 0.7})
        self.assertEqual(opts["num_predict"], 500)
        self.assertEqual(opts["temperature"], 0.7)

    def test_performance_monitor(self):
        pm = PerformanceMonitor()
        pm.record(100.0)
        pm.record(200.0)
        metrics = pm.get_metrics()
        self.assertEqual(metrics["total_requests"], 2)
        self.assertEqual(metrics["average_latency_ms"], 150.0)

    def test_model_cache(self):
        mc = ModelCache()
        mc.set("llama3:hello", "world")
        self.assertEqual(mc.get("llama3:hello"), "world")
        self.assertIsNone(mc.get("nonexistent"))

    @patch("urllib.request.urlopen")
    def test_ollama_client_generation(self, mock_urlopen):
        mock_response = MagicMock()
        mock_response.read.return_value = json.dumps({"response": "Olá do Ollama Lux!"}).encode("utf-8")
        mock_urlopen.return_value.__enter__.return_value = mock_response

        res = self.client.generate("llama3", "Olá")
        self.assertEqual(res, "Olá do Ollama Lux!")

if __name__ == "__main__":
    unittest.main()