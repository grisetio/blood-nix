from __future__ import annotations

import ctypes
from pathlib import Path

import tree_sitter


def load_language(grammar: Path, name: str) -> tree_sitter.Language:
    library = ctypes.PyDLL(str(grammar / "parser"))
    language = getattr(library, f"tree_sitter_{name}")
    language.restype = ctypes.c_void_p
    capsule = ctypes.pythonapi.PyCapsule_New
    capsule.argtypes = (ctypes.c_void_p, ctypes.c_char_p, ctypes.c_void_p)
    capsule.restype = ctypes.py_object
    return tree_sitter.Language(capsule(language(), b"tree_sitter.Language", None))
