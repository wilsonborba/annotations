"""Create static PDF faces from bundled Ubuntu Sans variable sources.

Dart PDF selects separate font files for weight/style; Flutter continues to use
its existing variable font family. Redistribution retains UbuntuSans-LICENCE.txt.
Development-only: requires fontTools (not part of the app runtime).
"""
from pathlib import Path
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

folder = Path(__file__).resolve().parents[1] / 'common/annotations_shared/lib/presentation/frontend/assets/fonts'
for italic, weight, output in [(False, 700, 'UbuntuSans-PDF-Bold.ttf'), (True, 400, 'UbuntuSans-PDF-Italic.ttf'), (True, 700, 'UbuntuSans-PDF-BoldItalic.ttf')]:
    source = folder / ('UbuntuSans-Italic-Variable.ttf' if italic else 'UbuntuSans-Variable.ttf')
    font = TTFont(source, recalcTimestamp=False)
    axes = {axis.axisTag: axis.defaultValue for axis in font['fvar'].axes}
    axes['wght'] = weight
    instance = instantiateVariableFont(font, axes, inplace=False)
    instance.recalcTimestamp = False
    instance.save(folder / output)
    print(output, (folder / output).stat().st_size)
