"""Integration registry for external coding tools."""

from sumire.integrations.base import Integration, IntegrationContext
from sumire.integrations.claude import ClaudeCodeIntegration
from sumire.integrations.claude_desktop_app import ClaudeDesktopAppIntegration
from sumire.integrations.codex import CodexIntegration
from sumire.integrations.codex_app import CodexAppIntegration
from sumire.integrations.copilot import CopilotIntegration
from sumire.integrations.dsh import DshIntegration
from sumire.integrations.hermes import HermesIntegration
from sumire.integrations.openclaw import OpenClawIntegration
from sumire.integrations.opencode import OpenCodeIntegration
from sumire.integrations.pi import PiIntegration
from sumire.integrations.vibe import VibeIntegration

INTEGRATIONS: dict[str, Integration] = {
    "claude": ClaudeCodeIntegration(),
    "claude_desktop": ClaudeDesktopAppIntegration(),
    "codex": CodexIntegration(),
    "codex_app": CodexAppIntegration(),
    "opencode": OpenCodeIntegration(),
    "openclaw": OpenClawIntegration(),
    "hermes": HermesIntegration(),
    "pi": PiIntegration(),
    "vibe": VibeIntegration(),
    "copilot": CopilotIntegration(),
    "dsh": DshIntegration(),
}


def get_integration(name: str) -> Integration | None:
    """Get an integration by name."""
    return INTEGRATIONS.get(name)


def list_integrations() -> list[Integration]:
    """List all available integrations."""
    return list(INTEGRATIONS.values())


__all__ = [
    "Integration",
    "IntegrationContext",
    "ClaudeCodeIntegration",
    "ClaudeDesktopAppIntegration",
    "CodexAppIntegration",
    "CopilotIntegration",
    "DshIntegration",
    "HermesIntegration",
    "INTEGRATIONS",
    "get_integration",
    "list_integrations",
]
