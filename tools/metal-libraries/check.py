# Copyright 2026 perogee
# Licensed under GPLv2 or any later version
# Refer to the license.txt file included.

"""Compiles the shaders that are written inside the app's source files, to show their errors.

The app compiles them itself, on the phone. Run from the repository, on a Mac.
"""

import pathlib
import re
import subprocess
import sys

failed = False
folders = ["src/honeybee/ios", "src/video_core/renderer_metal"]
headers = (path for folder in folders for path in pathlib.Path(folder).glob("*_shaders.h"))
for source in sorted(headers):
    text = source.read_text(encoding="utf-8")
    for shader in re.finditer(r'ShaderSource = @?R"\((.*?)\)"', text, re.DOTALL):
        # Errors then name the line in the source file.
        line = text.count("\n", 0, shader.start(1)) + 1
        result = subprocess.run(
            ["xcrun", "-sdk", "iphoneos", "metal", "-std=metal3.2", "-mios-version-min=27.0"]
            + ["-x", "metal", "-c", "-", "-o", "/dev/null"],
            input=f'#line {line} "{source.name}"\n{shader[1]}',
            encoding="utf-8",
        )
        print(source.name, "failed" if result.returncode else "compiles", flush=True)
        failed |= result.returncode != 0
sys.exit(failed)
