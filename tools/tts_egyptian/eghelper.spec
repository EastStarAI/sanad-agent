# -*- mode: python ; coding: utf-8 -*-
# SPDX-License-Identifier: GPL-3.0-only
# PyInstaller spec for tools/tts_egyptian/helper.py.
# Inputs are never tracked; name them through the environment:
#   APP_DIR   model repo checkout (code/, phonemizer/, <model>.onnx)
#   STAGE_DIR espeak build dir + tools-arz/ (required)
#   CACHE_DIR prebuilt lexicon cache (arz_frontend/tags-*.tsv.gz)
import os
from pathlib import Path

HERE = Path(SPECPATH)
APP = Path(os.environ["APP_DIR"]).resolve()
STAGE = Path(os.environ["STAGE_DIR"]).resolve()
CACHE = Path(os.environ["CACHE_DIR"]).resolve()

a = Analysis(
    [str(HERE / 'helper.py')],
    pathex=[str(APP / 'code')],
    binaries=[],
    datas=[
        (str(APP / 'code'), 'code'),
        (str(APP / 'phonemizer'), 'phonemizer'),
        (str(APP / 'tiny-voca-neural-egyptian-fp32.onnx'), '.'),
        (str(STAGE / 'espeak'), 'espeak'),
        (str(STAGE / 'tools-arz'), 'tools-arz'),
        (str(CACHE), 'cache'),
    ],
    hiddenimports=['arz_frontend', 'dizione'],
    hookspath=[],
    hooksconfig={},
    runtime_hooks=[],
    excludes=['torch', 'faster_whisper', 'ctranslate2', 'av', 'cffi', 'soundfile'],
    noarchive=False,
    optimize=0,
)
pyz = PYZ(a.pure)

exe = EXE(
    pyz,
    a.scripts,
    [],
    exclude_binaries=True,
    name='eghelper',
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=True,
    console=True,
    disable_windowed_traceback=False,
    argv_emulation=False,
    target_arch=None,
    codesign_identity=None,
    entitlements_file=None,
)
coll = COLLECT(
    exe,
    a.binaries,
    a.datas,
    strip=False,
    upx=True,
    upx_exclude=[],
    name='eghelper',
)
