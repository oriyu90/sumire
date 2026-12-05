# SPDX-License-Identifier: Apache-2.0
"""
MLX Model wrappers for oMLX.

This module provides wrappers around mlx-lm and mlx-embeddings
for integration with oMLX's model execution system.
"""

from sumire.models.llm import MLXLanguageModel
from sumire.models.embedding import MLXEmbeddingModel, EmbeddingOutput

__all__ = ["MLXLanguageModel", "MLXEmbeddingModel", "EmbeddingOutput"]
