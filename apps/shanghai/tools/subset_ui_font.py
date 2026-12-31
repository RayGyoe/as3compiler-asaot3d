# Subset MiSans-Regular.ttf to the exact character set used by Shanghai AS3 sources (plus ASCII),
# so the Web build ships a ~60 KB CJK fallback font instead of a 7.9 MB full TTF.
# Run from repository root:  python asaot3d/apps/shanghai/tools/subset_ui_font.py
import glob
import io
import os
from fontTools import subset
from fontTools.ttLib import TTFont

HERE = os.path.dirname(os.path.abspath(__file__))
APP_DIR = os.path.abspath(os.path.join(HERE, '..'))
REPO = os.path.abspath(os.path.join(APP_DIR, '..', '..'))
SRC_DIR = os.path.join(APP_DIR, 'src')
OUT_DIR = os.path.join(REPO, 'assets', 'shanghai', 'fonts')
OUT_TTF = os.path.join(OUT_DIR, 'Shanghai-UI.ttf')
FONT_SRC = os.path.join(os.path.dirname(REPO), 'as3compiler', 'examples', 'air-native', 'fonts', 'MiSans-Regular.ttf')

chars = set(chr(c) for c in range(32, 127))
for ch in '：，。（）【】《》＞「」·°—–…℃':
    chars.add(ch)
for p in glob.glob(os.path.join(SRC_DIR, '**', '*.as'), recursive=True):
    with io.open(p, encoding='utf-8') as f:
        for ch in f.read():
            if ord(ch) >= 0x20 and ch not in '\r\n\t':
                chars.add(ch)

os.makedirs(OUT_DIR, exist_ok=True)
opts = subset.Options()
opts.name_IDs = ['*']
opts.layout_features = ['*']
opts.notdef_glyph = True
opts.notdef_outline = True
sub = subset.Subsetter(options=opts)
font = TTFont(FONT_SRC)
sub.populate(text=''.join(sorted(chars)))
sub.subset(font)
font.save(OUT_TTF)

tt = TTFont(OUT_TTF)
cmap = tt.getBestCmap()
panel_txt = io.open(os.path.join(SRC_DIR, 'shcity', 'ShPanelView.as'), encoding='utf-8').read()
missing = sorted({ch for ch in panel_txt if ord(ch) > 0x2000 and ord(ch) not in cmap})
assert not missing, missing
print('Shanghai-UI.ttf: %d bytes, %d codepoints' % (os.path.getsize(OUT_TTF), len(cmap)))
