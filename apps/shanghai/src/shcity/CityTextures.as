// CityTextures -- every pixel the city wears, drawn into BitmapData at start-up.
//
// The reference builds its facades in a TSL fragment shader (fract() of a
// world-space uv  driving window grids). This port has no TSL and cannot need
// one: the same information (a window every 3.5 m, a mullion, a lit-window
// pattern at night) is a small tiling bitmap, and the geometry already carries
// metre-scaled uv runs (see CityGeo.addWall). Two things come out of that split:
//
//   * a facade tile is 2 bays wide and 6 storeys (masonry, belt course) or 4
//     storeys (curtain wall) tall, so ONE texture serves an 8 m walk-up and a
//     300 m tower at the same real-world window size; five styles (batch 21)
//     carry the reference's storey heights, bay widths and palettes;
//   * the night version is a SEPARATE emissive tile rather than a shader branch,
//     so "windows light up after dark" is one float (emissiveIntensity) per
//     material and the fragment program never changes.
//
// All textures are generated, never loaded: no PNGs in assets/, so the demo keeps
// working from a bare checkout and the pixel content stays reviewable here.
package shcity
{
    import flash.display.BitmapData;
    import flash.geom.Matrix;
    import flash.geom.Rectangle;
    import flash.text.TextField;
    import flash.text.TextFormat;

    import asaot.three.textures.Texture;

    public class CityTextures
    {
        // Deterministic LCG: the lit-window pattern must be identical on every run
        // (a screenshot diff would otherwise never reproduce).
        private static function rng(seed:int):Function
        {
            var s:uint = seed >>> 0;
            return function():Number
            {
                s = (s * 1664525 + 1013904223) >>> 0;
                return s / 4294967296;
            };
        }

        // ------------------------------------------------------------- facades
        //
        // BATCH 21: five facade styles, one per reference material (buildings.js
        // facades[]): two pre-war masonry styles (limestone / red brick) and three
        // curtain-wall styles (blue-teal, dark bronze, silver). Each style owns its
        // own storey height, bay width, palette, lit-window probability and warmth
        // (warm tungsten vs cool fluorescent); the style is picked per building
        // from its surveyed year and a mulberry32 tone of its footprint centre
        // (CityBuilder.facadeStyle), so the street mix comes out the same way.
        //
        // The reference evaluates all of this per pixel in TSL. We bake each style
        // into a 256x512 tile: 2 bays wide, 6 storeys tall for masonry (the
        // reference runs a belt course every 6 floors -- the top cell of the tile
        // carries it) and 4 storeys tall for curtain wall. The wall uv walks the
        // tile in metres (CityBuilder uses facadePeriodU/V), so a window is exactly
        // windowWidth x floorHeight on every building whatever its height.
        public static const FACADE_STYLES:int = 5;

        // Reference constants (buildings.js:159-210). Index = style.
        //   masonry 0/1: stone, trim, window glass;  curtain wall 2/3/4: glass tint, frame tint.
        private static const F_STONE:Array = [0xd8cdb8, 0xa45a45, 0x1a3a52, 0x242220, 0x264664];
        private static const F_TRIM:Array = [0x9e937f, 0xcab9a0, 0x3b4c5b, 0x3c3631, 0xb0bcc8];
        private static const F_GLASS:Array = [0x1a2836, 0x16222e, 0x1a3a52, 0x242220, 0x264664];
        private static const F_WINW:Array = [2.6, 2.4, 2.7, 2.5, 2.9];
        private static const F_FLOORH:Array = [3.7, 3.5, 3.9, 3.8, 4.1];
        private static const F_LIT:Array = [0.54, 0.56, 0.60, 0.64, 0.58];
        private static const F_WARM:Array = [0.80, 0.86, 0.52, 0.72, 0.48];

        public static function facadeIsGlass(style:int):Boolean
        {
            return style >= 2;
        }

        public static function facadeFloorH(style:int):Number
        {
            return Number(F_FLOORH[style]);
        }

        public static function facadeBayW(style:int):Number
        {
            return Number(F_WINW[style]);
        }

        // One tile is 2 bays wide; masonry is 6 storeys tall (belt course), glass 4.
        public static function facadePeriodU(style:int):Number
        {
            return Number(F_WINW[style]) * 2.0;
        }

        public static function facadePeriodV(style:int):Number
        {
            return Number(F_FLOORH[style]) * (style >= 2 ? 4.0 : 6.0);
        }

        // Deterministic 0..1 hash for a facade cell (column, storey) of a style.
        private static function cellHash(ix:int, iy:int, seed:int):Number
        {
            var h:int = (ix * 374761393 + iy * 668265263 + seed * 1274126177) | 0;
            h = (h ^ (h >>> 13)) | 0;
            h = (h * 1274126177) | 0;
            h = (h ^ (h >>> 16)) | 0;
            return ((h >>> 0) % 100000) / 100000.0;
        }

        // style in 0..4, night = emissive companion (black walls, lit windows only).
        public static function facadeTile(style:int, night:Boolean):BitmapData
        {
            var w:int = 256;
            var h:int = 512;
            var bmp:BitmapData = new BitmapData(w, h, false, 0x000000);
            var r:Function = rng(night ? (0x51af93 + style * 977) : (0x2f8c11 + style * 977));
            var stone:uint = uint(F_STONE[style]);
            var trim:uint = uint(F_TRIM[style]);
            var gcol:uint = uint(F_GLASS[style]);
            var litP:Number = Number(F_LIT[style]);
            var warmth:Number = Number(F_WARM[style]);
            if (style >= 2) _glassTile(bmp, w, h, r, style, night, stone, trim, litP, warmth);
            else _masonryTile(bmp, w, h, r, style, night, stone, trim, gcol, litP, warmth);
            return bmp;
        }

        // Pre-war masonry: running-bond brick (0.24 x 0.56 m) with per-brick tint,
        // a 6-storey belt course in the top cell, 50% x 58% window openings with a
        // lintel shadow, recess, sill and double-hung sash, and a window AC unit on
        // ~12% of the windows (reference windowRatioX/Y, brickH/L, hasAC).
        private static function _masonryTile(bmp:BitmapData, w:int, h:int, r:Function, style:int,
                                            night:Boolean, stone:uint, trim:uint, gcol:uint,
                                            litP:Number, warmth:Number):void
        {
            var bays:int = 2;
            var floors:int = 6;
            var cw:Number = w / bays;
            var ch:Number = h / floors;
            var pu:Number = facadePeriodU(style);
            var pv:Number = facadePeriodV(style);
            var i:int;
            var j:int;
            var x0:int;
            var y0:int;
            var ww:int;
            var wh:int;

            if (night) bmp.fillRect(new Rectangle(0, 0, w, h), 0x000000);
            else
            {
                bmp.fillRect(new Rectangle(0, 0, w, h), stone);
                // Running bond: a whole number of bricks per tile so the seam is invisible.
                var nRow:int = int(Math.round(pv / 0.24));
                var nCol:int = int(Math.round(pu / 0.56));
                var bh:Number = h / nRow;
                var bw:Number = w / nCol;
                var row:int;
                for (row = 0; row < nRow; row++)
                {
                    var ry0:int = int(Math.round(row * bh));
                    var ry1:int = int(Math.round((row + 1) * bh));
                    bmp.fillRect(new Rectangle(0, ry0, w, 1), scaleColor(stone, 0.66));
                    var off:Number = (row & 1) * bw * 0.5;
                    var col:int;
                    for (col = -1; col < nCol; col++)
                    {
                        var bx0:int = int(Math.round(col * bw + off));
                        var bx1:int = int(Math.round((col + 1) * bw + off));
                        if (bx1 <= 0 || bx0 >= w) continue;
                        var kb:Number = 0.90 + r() * 0.18;
                        var warmShift:Number = (r() - 0.5) * 0.10;
                        var tint:uint = scaleColor(stone, kb);
                        var tr:int = int(((tint >> 16) & 0xff) * (1 + warmShift));
                        var tg:int = int((tint >> 8) & 0xff);
                        var tb:int = int((tint & 0xff) * (1 - warmShift));
                        if (tr > 255) tr = 255;
                        if (tb > 255) tb = 255;
                        tint = (tr << 16) | (tg << 8) | tb;
                        var cx0:int = bx0 < 0 ? 0 : bx0;
                        var cx1:int = bx1 > w ? w : bx1;
                        if (cx1 - cx0 > 1)
                        {
                            bmp.fillRect(new Rectangle(cx0, ry0 + 1, cx1 - cx0 - 1, ry1 - ry0 - 1), tint);
                        }
                        if (bx0 >= 0 && bx0 < w)
                        {
                            bmp.fillRect(new Rectangle(bx0, ry0 + 1, 1, ry1 - ry0 - 1), scaleColor(stone, 0.72));
                        }
                    }
                }
            }

            for (j = 0; j < floors; j++)
            {
                var belt:Boolean = (j == 0);
                var cy0:int = int(Math.round(j * ch));
                var chI:int = int(Math.round((j + 1) * ch)) - cy0;

                // Belt course (reference isCornice: top 14% of the belt floor):
                // trim stone with a shadow band under it.
                if (!night && belt)
                {
                    var bandH:int = int(chI * 0.14);
                    bmp.fillRect(new Rectangle(0, cy0, w, bandH), trim);
                    bmp.fillRect(new Rectangle(0, cy0, w, 2), scaleColor(trim, 1.22));
                    bmp.fillRect(new Rectangle(0, cy0 + bandH, w, int(chI * 0.06)), scaleColor(stone, 0.68));
                }

                for (i = 0; i < bays; i++)
                {
                    x0 = int(Math.round(i * cw + cw * 0.25));
                    ww = int(Math.round(cw * 0.50));
                    y0 = cy0 + int(Math.round(chI * 0.21));
                    wh = int(Math.round(chI * 0.58));
                    var x1:int = x0 + ww;
                    var y1:int = y0 + wh;

                    if (night)
                    {
                        // Lit probability: uLitProbability * 0.62 (reference apartmentInteriorBehind).
                        var roll:Number = r();
                        if (roll < litP * 0.62)
                        {
                            var isWarm:Boolean = r() < warmth;
                            var lit:uint = isWarm ? 0xffd79a : 0xcfe0f4;
                            if (!isWarm && r() < 0.3) lit = 0xe6eefc;
                            var kk:Number = 0.55 + r() * 0.45;
                            bmp.fillRect(new Rectangle(x0, y0, ww, wh), scaleColor(lit, kk));
                            // Interior depth: a brighter lower band (a lit room's
                            // floor bounce) and an optional darker ceiling / blind band.
                            bmp.fillRect(new Rectangle(x0, y1 - int(wh * 0.28), ww, int(wh * 0.28)), scaleColor(lit, kk * 1.08));
                            if (r() < 0.45)
                            {
                                var bhN:int = int(wh * (0.15 + r() * 0.38));
                                bmp.fillRect(new Rectangle(x0, y0, ww, bhN), scaleColor(lit, kk * 0.30));
                            }
                            // The sash is opaque: dark cross over the lit pane.
                            bmp.fillRect(new Rectangle(x0, y0 + int(wh * 0.46), ww, 2), 0x000000);
                            bmp.fillRect(new Rectangle(x0 + (ww >> 1), y0, 1, wh), 0x000000);
                        }
                    }
                    else
                    {
                        // Lintel (proud trim) with its shadow line, then the reveal.
                        var lh:int = int(chI * 0.13);
                        bmp.fillRect(new Rectangle(x0 - 3, y0 - lh, ww + 6, lh - 2), scaleColor(trim, 1.06));
                        bmp.fillRect(new Rectangle(x0 - 3, y0 - 2, ww + 6, 2), scaleColor(stone, 0.55));
                        bmp.fillRect(new Rectangle(x0 - 2, y0, ww + 4, wh + 2), scaleColor(stone, 0.60));
                        // Pane: grimy soda-lime glazing -- the window glass colour
                        // with the reflected sky baked into the upper third.
                        bmp.fillRect(new Rectangle(x0, y0, ww, wh), gcol);
                        var topH:int = int(wh * 0.30);
                        bmp.fillRect(new Rectangle(x0, y0, ww, topH), mixColor(gcol, 0x7f9eb8, 0.58));
                        bmp.fillRect(new Rectangle(x0, y0 + topH, ww, int(wh * 0.14)), mixColor(gcol, 0x5d7c96, 0.32));
                        // Jamb shadow on the left reveal (reference jambShadow).
                        bmp.fillRect(new Rectangle(x0, y0, int(cw * 0.08), wh), scaleColor(gcol, 0.45));
                        // Double-hung sash: meeting rail at 0.52 of the cell (46% of the opening).
                        var rail:uint = 0xd8d1c4;
                        bmp.fillRect(new Rectangle(x0, y0 + int(wh * 0.46), ww, 2), rail);
                        bmp.fillRect(new Rectangle(x0 + (ww >> 1), y0, 1, wh), scaleColor(rail, 0.72));
                        bmp.fillRect(new Rectangle(x0, y0, ww, 1), scaleColor(rail, 0.80));
                        bmp.fillRect(new Rectangle(x0, y1 - 1, ww, 1), scaleColor(rail, 0.80));
                        // Sill: proud, lit on top, shadowed underneath -- none on the belt floor.
                        if (!belt)
                        {
                            var sillH:int = int(chI * 0.032);
                            bmp.fillRect(new Rectangle(x0 - 4, y1 + 2, ww + 8, sillH), scaleColor(trim, 1.12));
                            bmp.fillRect(new Rectangle(x0 - 4, y1 + 2 + sillH, ww + 8, int(chI * 0.043)), scaleColor(stone, 0.62));
                        }
                        // Window AC unit on ~12% of the windows (reference hasAC: hash >= 0.88).
                        if (!belt && cellHash(i, j, style + 11) >= 0.88)
                        {
                            var ax0:int = int(Math.round(i * cw + cw * 0.31));
                            var aw:int = int(Math.round(cw * 0.38));
                            var ay0:int = cy0 + int(Math.round(chI * 0.57));
                            var ah:int = int(Math.round(chI * 0.22));
                            var pk:Number = cellHash(i, j, style + 53);
                            var plastic:uint = mixColor(0xf0eee8, 0xcac6bc, pk);
                            bmp.fillRect(new Rectangle(ax0, ay0, aw, ah), plastic);
                            bmp.fillRect(new Rectangle(ax0, ay0, aw, 1), scaleColor(plastic, 1.08));
                            bmp.fillRect(new Rectangle(ax0, ay0 + ah - 1, aw, 1), scaleColor(plastic, 0.55));
                            var sl:int;
                            for (sl = 0; sl < 5; sl++)
                            {
                                var sy:int = ay0 + 2 + int(sl * (ah - 4) / 5.0);
                                bmp.fillRect(new Rectangle(ax0 + 2, sy, aw - 4, 1), scaleColor(plastic, 0.70));
                            }
                            bmp.fillRect(new Rectangle(ax0 - 1, ay0 + ah, aw + 2, 2), scaleColor(stone, 0.60));
                        }
                    }
                }
            }
        }

        // Curtain wall (reference createCurtainWallMaterial): mullion 0.075 of a bay,
        // spandrel 0.20 of a storey, frame tint with a darker spandrel band, and a
        // pane whose baked gradient runs from the reflected sky at the top to the
        // glass tint at the sill; ~1 pane in 3 carries a neighbouring tower's
        // silhouette. Night: litProbability * 0.65 (reference apartmentInteriorBehind).
        private static function _glassTile(bmp:BitmapData, w:int, h:int, r:Function, style:int,
                                           night:Boolean, glass:uint, frame:uint,
                                           litP:Number, warmth:Number):void
        {
            var bays:int = 2;
            var floors:int = 4;
            var cw:Number = w / bays;
            var ch:Number = h / floors;
            var i:int;
            var j:int;

            if (night) bmp.fillRect(new Rectangle(0, 0, w, h), 0x000000);
            else bmp.fillRect(new Rectangle(0, 0, w, h), frame);

            for (j = 0; j < floors; j++)
            {
                for (i = 0; i < bays; i++)
                {
                    var cx0:int = int(Math.round(i * cw));
                    var cy0:int = int(Math.round(j * ch));
                    var cwi:int = int(Math.round((i + 1) * cw)) - cx0;
                    var chi:int = int(Math.round((j + 1) * ch)) - cy0;
                    // Pane: cellUV.x in [0.075, 0.925], cellUV.y in [0.20, 0.925].
                    var px0:int = cx0 + int(Math.round(cwi * 0.075));
                    var px1:int = cx0 + int(Math.round(cwi * 0.925));
                    var py0:int = cy0 + int(Math.round(chi * 0.075));
                    var py1:int = cy0 + int(Math.round(chi * 0.80));
                    var pw:int = px1 - px0;
                    var ph:int = py1 - py0;

                    if (night)
                    {
                        var roll:Number = r();
                        if (roll < litP * 0.65)
                        {
                            var isWarm:Boolean = r() < warmth;
                            var lit:uint = isWarm ? 0xffd79a : 0xc9dcf2;
                            var kk:Number = 0.50 + r() * 0.50;
                            bmp.fillRect(new Rectangle(px0, py0, pw, ph), scaleColor(lit, kk));
                            bmp.fillRect(new Rectangle(px0, py0, pw, int(ph * 0.18)), scaleColor(lit, kk * 0.55));
                            bmp.fillRect(new Rectangle(px0, py0 + int(ph * 0.70), pw, int(ph * 0.30)), scaleColor(lit, kk * 1.06));
                            if (r() < 0.30)
                            {
                                var bx:int = px0 + int(pw * (0.25 + r() * 0.45));
                                bmp.fillRect(new Rectangle(bx, py0, int(pw * 0.16), ph), 0x000000);
                            }
                        }
                    }
                    else
                    {
                        // Spandrel panel below the sill (cellUV.y < 0.20): frame * 0.52.
                        bmp.fillRect(new Rectangle(cx0, py1, cwi, cy0 + chi - py1), scaleColor(frame, 0.52));
                        // Pane: glass tint with the sky reflected at the top.
                        bmp.fillRect(new Rectangle(px0, py0, pw, ph), glass);
                        bmp.fillRect(new Rectangle(px0, py0, pw, int(ph * 0.26)), mixColor(glass, 0xdcebf4, 0.52));
                        bmp.fillRect(new Rectangle(px0, py0 + int(ph * 0.26), pw, int(ph * 0.30)), mixColor(glass, 0x9fc4e0, 0.28));
                        bmp.fillRect(new Rectangle(px0, py0 + int(ph * 0.74), pw, ph - int(ph * 0.74)), mixColor(glass, 0x8fa8ba, 0.10));
                        // Reflected neighbour tower on ~1 pane in 3: a dark band over
                        // the lower part with a lit edge at its top.
                        if (cellHash(i, j, style + 31) < 0.34)
                        {
                            var th:Number = 0.42 + cellHash(i, j, style + 67) * 0.30;
                            var ty0:int = py0 + int(ph * (1.0 - th));
                            bmp.fillRect(new Rectangle(px0, ty0, pw, py1 - ty0), mixColor(glass, 0x0c1420, 0.70));
                            bmp.fillRect(new Rectangle(px0, ty0, pw, 2), mixColor(glass, 0x9fb8c8, 0.35));
                            var gy:int;
                            for (gy = ty0 + 5; gy < py1 - 2; gy += 6)
                            {
                                bmp.fillRect(new Rectangle(px0 + 2, gy, pw - 4, 1), mixColor(glass, 0x2a3a48, 0.55));
                            }
                        }
                        // Sun glint high on the pane and the mullion's inner shadow.
                        bmp.fillRect(new Rectangle(px0 + int(pw * 0.18), py0 + 3, int(pw * 0.26), 2), mixColor(glass, 0xffffff, 0.30));
                        bmp.fillRect(new Rectangle(px0, py0, pw, 1), scaleColor(frame, 0.40));
                        bmp.fillRect(new Rectangle(px0, py0, 1, ph), scaleColor(frame, 0.55));
                    }
                }
            }
        }

        private static function scaleColor(hex:uint, k:Number):uint
        {
            var r:int = int(((hex >> 16) & 0xff) * k);
            var g:int = int(((hex >> 8) & 0xff) * k);
            var b:int = int((hex & 0xff) * k);
            return (r << 16) | (g << 8) | b;
        }

        public static function facade(style:int, night:Boolean):Texture
        {
            var tex:Texture = new Texture(facadeTile(style, night));
            tex.wrapS = Texture.RepeatWrapping;
            tex.wrapT = Texture.RepeatWrapping;
            tex.magFilter = Texture.LinearFilter;
            tex.minFilter = Texture.LinearMipmapLinearFilter;
            tex.generateMipmaps = true;
            tex.colorSpace = Texture.SRGBColorSpace;
            return tex;
        }

        // ------------------------------------------------ storefronts (ground floor)

        // One tile = 4 m of frontage x one storey (STORE_HEIGHT). `night` is the
        // emissive companion: the same graphic with the glass lit and the walls
        // black, so a shop window glows after dark while its masonry does not.
        //
        // WHY A SEPARATE BAND AND NOT A FACADE VARIANT: the facade uv wraps every
        // 4 floors, so there is no v range that means "ground floor" -- baking a
        // shopfront into the facade tile would put one on every storey. Hence a
        // second quad strip per wall, 8 cm proud of the facade, with its own
        // material. This is the one place the city reads as inhabited at eye
        // level, so it is worth the extra draw.
        public static const STORE_HEIGHT:Number = 4.2;
        public static const STORE_BAY:Number = 8.0;   // two bays per tile

        public static function storefrontTile(night:Boolean):BitmapData
        {
            // TWO bays per tile, and they are NOT the same: with 4 m per tile every
            // shop on the block lit identically and the ground floor read as one
            // continuous light strip. Bay 0 is a bright shop, bay 1 is a shuttered
            // or dim one -- that alternation is most of what makes a retail block
            // look inhabited rather than rendered.
            var w:int = 256;
            var h:int = 128;
            var bayW:int = w / 2;
            var signH:Number = h * 0.16;
            var plinthH:Number = h * 0.12;
            var glassH:Number = h - signH - plinthH;

            var bmp:BitmapData = new BitmapData(w, h, false, 0x000000);
            var r:Function = rng(night ? 0x5eed01 : 0x5eed02);

            if (night) bmp.fillRect(new Rectangle(0, 0, w, h), 0x000000);

            var fascia:Array = [0x3a6178, 0x6d4744, 0x4a6a4e, 0x5a5278, 0x7a5a34];

            var bay:int;
            for (bay = 0; bay < 2; bay++)
            {
                var bx:int = bay * bayW;
                var open:Boolean = (bay == 0);

                // Fascia over this bay only: two shops, two signs.
                var sign:uint = uint(fascia[int(r() * fascia.length)]);
                bmp.fillRect(new Rectangle(bx, 0, bayW, signH),
                             night ? sign : scaleColor(sign, 0.85));

                var letters:int = open ? (2 + int(r() * 3)) : 1;
                var li:int;
                for (li = 0; li < letters; li++)
                {
                    var lw:int = 8 + int(r() * 16);
                    bmp.fillRect(new Rectangle(bx + int(8 + r() * (bayW - 32)),
                                               int(3 + r() * (signH - 12)), lw, 5),
                                 open ? (night ? 0xfdf6e6 : 0xdfd8c8) : 0x8e8b82);
                }

                var glassTop:int = int(signH);
                if (night)
                {
                    if (open)
                    {
                        bmp.fillRect(new Rectangle(bx, glassTop, bayW, glassH), 0x2a1f14);
                        var gy:int;
                        for (gy = glassTop + 6; gy < glassTop + glassH - 4; gy += 14)
                        {
                            bmp.fillRect(new Rectangle(bx + 4, gy, bayW - 8, 9),
                                         scaleColor(0xffd9a0, 0.42 + 0.40 * r()));
                        }
                    }
                    else
                    {
                        // Shuttered: a roller grille, lit only by the street.
                        bmp.fillRect(new Rectangle(bx, glassTop, bayW, glassH), 0x1b1a18);
                        var sy:int;
                        for (sy = glassTop + 3; sy < glassTop + glassH - 2; sy += 6)
                        {
                            bmp.fillRect(new Rectangle(bx + 2, sy, bayW - 4, 2), 0x2a2723);
                        }
                    }
                }
                else
                {
                    if (open)
                    {
                        // Daylight shop window (gap batch P0-C): a ROOM behind glass.
                        // The old bay was three flat blue rectangles; the reference's
                        // shops read as lit interiors -- back wall, shelves with
                        // goods, a doorway, and a sheen on the glass.
                        bmp.fillRect(new Rectangle(bx, glassTop, bayW, glassH), 0x39454f);        // frame shadow
                        bmp.fillRect(new Rectangle(bx + 3, glassTop + 4, bayW - 6, glassH - 8), 0x2b3036); // room
                        bmp.fillRect(new Rectangle(bx + 6, glassTop + 10, bayW - 12, int(glassH * 0.44)), 0x6f6250); // back wall
                        var goods:Array = [0xb9a37e, 0x8d6f5a, 0xc9c2a8, 0x7a8a92];
                        var sh:int;
                        for (sh = 0; sh < 3; sh++)
                        {
                            var shy:int = glassTop + 14 + sh * int(glassH * 0.26);
                            bmp.fillRect(new Rectangle(bx + 8, shy, bayW - 16, 3), 0x9c8d72);
                            var it:int;
                            for (it = 0; it < 5; it++)
                            {
                                var ix:int = bx + 10 + it * int((bayW - 24) / 5);
                                bmp.fillRect(new Rectangle(ix, shy - 5, 5, 5), uint(goods[(it + sh) % 4]));
                            }
                        }
                        // doorway at the right edge of the bay
                        bmp.fillRect(new Rectangle(bx + bayW - 30, glassTop + int(glassH * 0.16), 22, glassH - int(glassH * 0.16) - 6), 0x1c2023);
                        bmp.fillRect(new Rectangle(bx + bayW - 29, glassTop + int(glassH * 0.18), 20, 3), 0x8f8a7c);
                        // glass sheen: diagonal streaks across the pane
                        var q:int;
                        for (q = 2; q < glassH - 4; q += 2)
                        {
                            var gx:int = bx + 6 + ((q * 3) % (bayW - 30));
                            bmp.fillRect(new Rectangle(gx, glassTop + q, 5, 1), 0x8ea2b0);
                        }
                        bmp.fillRect(new Rectangle(bx + 4, glassTop + 2, bayW - 8, 2), 0x8a99a6);
                    }
                    else
                    {
                        bmp.fillRect(new Rectangle(bx, glassTop, bayW, glassH), 0x3c4147);
                        var dy:int;
                        for (dy = glassTop + 3; dy < glassTop + glassH - 2; dy += 6)
                        {
                            bmp.fillRect(new Rectangle(bx + 2, dy, bayW - 4, 2), 0x4a5057);
                        }
                    }
                }

                // Mullions and reveal for this bay.
                var mx:int;
                for (mx = 0; mx < 2; mx++)
                {
                    bmp.fillRect(new Rectangle(bx + int(bayW * (0.34 + 0.33 * mx)) - 1, glassTop, 2, glassH),
                                 night ? 0x120e0a : 0x22292f);
                }
                bmp.fillRect(new Rectangle(bx, glassTop, 3, glassH), night ? 0x120e0a : 0x22292f);
                bmp.fillRect(new Rectangle(bx + bayW - 3, glassTop, 3, glassH), night ? 0x120e0a : 0x22292f);
            }

            // Plinth: one continuous granite base course across both bays.
            var base:uint = night ? 0x0a0a0b : 0x33363a;
            bmp.fillRect(new Rectangle(0, h - plinthH, w, plinthH), base);
            if (!night) bmp.fillRect(new Rectangle(0, h - plinthH, w, 2), 0x454a50);
            return bmp;
        }

        public static function storefront(night:Boolean):Texture
        {
            var tex:Texture = new Texture(storefrontTile(night));
            tex.wrapS = Texture.RepeatWrapping;
            // v must NOT wrap: one tile is exactly one storey, and wrapping would
            // smear the plinth into the sign band on the top row.
            tex.wrapT = Texture.ClampToEdgeWrapping;
            tex.magFilter = Texture.LinearFilter;
            tex.minFilter = Texture.LinearMipmapLinearFilter;
            tex.generateMipmaps = true;
            tex.colorSpace = Texture.SRGBColorSpace;
            return tex;
        }

        // Contact-shadow feather: black, with alpha falling off along v. Sampled by
        // the strip that hugs every building base (see CityBuilder). The falloff is
        // 1-x^2 rather than linear: a linear ramp reads as a painted grey border,
        // an eased one reads as light being blocked.
        public static function contactShadow():Texture
        {
            var w:int = 4;
            var h:int = 64;
            var bmp:BitmapData = new BitmapData(w, h, true, 0x00000000);
            var y:int;
            for (y = 0; y < h; y++)
            {
                var t:Number = y / (h - 1);
                var a:Number = 1 - t * t;
                if (a < 0) a = 0;
                // P2: 0.55 -> 0.72 (the README's x1.3). The strip was reading as a
                // faint smudge in the near street shots; at 0.72 a building base sits
                // on the pavement instead of hovering over it.
                var alpha:uint = uint(a * 255 * 0.72);
                // RGB must be non-zero even though the shadow is black: this
                // BitmapData ends up as a premultiplied Stage3D texture, and a
                // texel of (0,0,0,alpha) is indistinguishable from an empty one --
                // the first version of this strip was invisible for exactly that
                // reason (PROBE: red, opaque -> band visible).
                bmp.fillRect(new Rectangle(0, y, w, 1), (alpha << 24) | 0x181818);
            }
            var tex:Texture = new Texture(bmp);
            tex.wrapS = Texture.ClampToEdgeWrapping;
            tex.wrapT = Texture.ClampToEdgeWrapping;
            tex.magFilter = Texture.LinearFilter;
            tex.minFilter = Texture.LinearFilter;
            tex.generateMipmaps = false;
            return tex;
        }

        // ---------------------------------------------------------------- foliage

        // A leaf cluster on a TRANSPARENT tile, drawn as an alpha-tested billboard
        // (three crossed quads per tree). Why not geometry: a cone reads as a party
        // hat at any distance, and a real canopy made of enough triangles to look
        // leafy would cost more than the entire building mesh. Why alpha TEST and
        // not blending: cut-out foliage stays in the opaque pass, so it needs no
        // sorting and can keep writing depth, which is what lets it overlap itself.
        //
        // The silhouette matters more than the individual leaves: blobs are placed
        // inside a disc with a soft edge, and the rim is deliberately ragged so the
        // cluster does not read as a circle.
        public static function leafTile(kind:int):BitmapData
        {
            // 256, not 128: a street tree is ~5 m across and sits 3-8 m from the
            // camera, so its canopy covers a few hundred pixels. At 128 the leaf
            // clusters turned into visible squares.
            var w:int = 256;
            var h:int = 256;
            // true = 32-bit with alpha; the transparent texels are what alphaTest
            // throws away.
            var bmp:BitmapData = new BitmapData(w, h, true, 0x00000000);
            var r:Function = rng(0x1eaf00 + kind * 7919);
            var cx:Number = w * 0.5;
            var cy:Number = h * 0.5;
            // 0.38, not 0.46: the blobs themselves are ~0.05 wide, and a cluster
            // that runs into the tile edge gets cut off square by the quad.
            var radius:Number = w * 0.38;

            // Dark mass first, then mid, then highlights: painting back to front is
            // what gives a flat cut-out a sense of depth. Greens are muted on
            // purpose -- saturated foliage under a 2.4x sun clips to mint.
            // P1: an extra darkest layer first, so the interior of the crown keeps
            // some depth after the 4th card and the taller canopy thin out the blobs.
            var layers:Array = [0x1f2e18, 0x2b3d20, 0x394f28, 0x466132, 0x54713b];
            var li:int;
            for (li = 0; li < layers.length; li++)
            {
                var count:int = (li == 0) ? 46 : 34;
                var b:int;
                for (b = 0; b < count; b++)
                {
                    // sqrt keeps the blobs area-uniform instead of piling up in the
                    // middle, which is what makes a canopy look hollow at the rim.
                    var ang:Number = r() * 6.2831853;
                    var dist:Number = Math.sqrt(r()) * radius * (0.72 + 0.28 * (li / layers.length));
                    var bx:Number = cx + Math.cos(ang) * dist;
                    var by:Number = cy + Math.sin(ang) * dist * 0.9;
                    var br:Number = w * (0.022 + 0.020 * r());
                    _blob(bmp, bx, by, br, uint(layers[li]), 0.88 + 0.12 * r());
                }
            }
            // A few bright tips on the top half only: the sky is the only thing
            // above a canopy, so the lit face is the up-facing one.
            var t:int;
            for (t = 0; t < 26; t++)
            {
                var ta:Number = r() * 6.2831853;
                var td:Number = Math.sqrt(r()) * radius * 0.9;
                _blob(bmp, cx + Math.cos(ta) * td, cy + Math.sin(ta) * td * 0.9 - radius * 0.18,
                          w * (0.012 + 0.012 * r()), 0x6d8a4a, 0.75);
            }
            // P1: a brighter top pass over the upper quarter of the crown -- the
            // horizontal cap quad and the top of every card sample this zone, so
            // the lit face of the canopy is visibly lighter than its underside.
            var tt:int;
            for (tt = 0; tt < 18; tt++)
            {
                var tba:Number = r() * 6.2831853;
                var tbd:Number = Math.sqrt(r()) * radius * 0.7;
                _blob(bmp, cx + Math.cos(tba) * tbd, cy - radius * 0.45 + Math.sin(tba) * tbd * 0.4,
                          w * (0.014 + 0.012 * r()), 0x86a562, 0.62);
            }
            return bmp;
        }

        // One soft-edged ellipse, written row by row (BitmapData here has no
        // drawEllipse in the AOT kit, and a fillRect per row is cheap enough for a
        // texture that is generated once).
        private static function _blob(bmp:BitmapData, cx:Number, cy:Number, r:Number,
                                      color:uint, alpha:Number):void
        {
            var rr:uint = uint((color >> 16) & 0xff);
            var gg:uint = uint((color >> 8) & 0xff);
            var bb:uint = uint(color & 0xff);
            var a:uint = uint(alpha * 255);
            var argb:uint = (a << 24) | (rr << 16) | (gg << 8) | bb;
            var y0:int = int(Math.max(0, cy - r));
            var y1:int = int(Math.min(bmp.height - 1, cy + r));
            var y:int;
            for (y = y0; y <= y1; y++)
            {
                var dy:Number = (y + 0.5 - cy) / r;
                var span:Number = 1 - dy * dy;
                if (span <= 0) continue;
                var half:Number = Math.sqrt(span) * r;
                var x0:int = int(Math.max(0, cx - half));
                var x1:int = int(Math.min(bmp.width - 1, cx + half));
                if (x1 < x0) continue;
                bmp.fillRect(new Rectangle(x0, y, x1 - x0 + 1, 1), argb);
            }
        }

        public static function leaves(kind:int):Texture
        {
            var tex:Texture = new Texture(leafTile(kind));
            tex.wrapS = Texture.ClampToEdgeWrapping;
            tex.wrapT = Texture.ClampToEdgeWrapping;
            tex.magFilter = Texture.LinearFilter;
            tex.minFilter = Texture.LinearMipmapLinearFilter;
            tex.generateMipmaps = true;
            tex.colorSpace = Texture.SRGBColorSpace;
            return tex;
        }

        // ------------------------------------------------------------------ ground

        // A Times Square screen. Content is deliberately abstract: a few bright
        // bands and a block of colour read as "advertising" at any distance, and
        // an abstract screen never goes stale the way a fake brand name would.
        // One tile per kind, so five screens are five materials and five draws.
        public static function billboardTile(kind:int):BitmapData
        {
            var w:int = 128;
            var h:int = 64;
            var bmp:BitmapData = new BitmapData(w, h, false, 0x07090c);
            var r:Function = rng(0x9e3779b1 + kind * 7919);
            var palettes:Array = [
                [0xff2b2b, 0xffe9e9, 0x8a0000],
                [0x1f9bff, 0xd8f2ff, 0x003a66],
                [0xffd21f, 0x2a1e00, 0xfff6cc],
                [0xff3fbf, 0x2a0020, 0xffd8f4],
                [0x22e08a, 0x03291a, 0xd8fff0]
            ];
            var pal:Array = palettes[kind % palettes.length];
            var i:int;
            // Bright field with a darker gradient at the bottom, like a lit panel.
            for (i = 0; i < h; i++)
            {
                var k:Number = 1 - 0.45 * (i / (h - 1));
                bmp.fillRect(new Rectangle(0, i, w, 1), scaleColor(uint(pal[0]), k));
            }
            // Content: bars and pips in the palette's light colour.
            var bands:int = 4 + int(r() * 4);
            for (i = 0; i < bands; i++)
            {
                var by:int = int(r() * (h - 10));
                var bh:int = 4 + int(r() * 10);
                bmp.fillRect(new Rectangle(int(r() * 20), by, w - int(r() * 24), bh),
                             uint(pal[1]));
            }
            var pips:int = 8 + int(r() * 8);
            for (i = 0; i < pips; i++)
            {
                var pw:int = 6 + int(r() * 16);
                bmp.fillRect(new Rectangle(int(r() * (w - pw)), int(r() * (h - pw)), pw, pw),
                             uint(pal[2]));
            }
            // Returned bare, not through tiled(): a screen's uv is one unit square,
            // so there is no wrap mode to pick and the caller owns the Texture.
            return bmp;
        }

        // Asphalt: mid grey with a fine value noise so a 12 km plane does not read
        // as one flat fill. The value is deliberately NOT "real asphalt" dark
        // (0x3b3d40): without an environment map the only light on the road is the
        // sun plus a small ambient term, and a 4% albedo road came out at 12/255 --
        // black. 0x5d6063 is a photographically wrong, perceptually right road.
        public static function asphalt():Texture
        {
            var size:int = 128;
            // Light balance, take three (README "光照平衡"): 0x4a4e52 measured a road
            // mean of ~36 against the reference's ~59 while the pavement sat at ~90
            // against ~21-54 -- the road was too dark AND the pavement too pale, so
            // the two surfaces met in the middle. Two passes: 0x4a4e52 -> 0x5d6164
            // -> 0x6c7074 (road rendered ~36 -> ~46) with the pavement going the
            // other way (see sidewalk() below); the ratio is what the reference
            // shows, not the absolute level (this demo's exposure is deliberately
            // brighter than the reference's).
            var bmp:BitmapData = new BitmapData(size, size, false, 0x6c7074);
            var r:Function = rng(0x1c0ffee);
            var i:int;
            var j:int;
            for (j = 0; j < size; j += 2)
            {
                for (i = 0; i < size; i += 2)
                {
                    var k:Number = 0.88 + r() * 0.24;
                    bmp.fillRect(new Rectangle(i, j, 2, 2), scaleColor(0x6d7175, k));
                }
            }

            // Gap batch P0-A (remaining): the tile is 128 px over 40 m (the ground
            // plane repeats 400x across 16 km), so everything below is a 2-10 m
            // feature -- exactly the scale a uniform 0.6 m noise tile cannot show.
            // All of it is subtle on purpose: the wet-road reflection samples the
            // same surface and a busier tile would read as a dirty texture.
            var c0:int;
            var c1:int;
            // 1) Wheel paths: two longitudinal bands of polished (slightly lighter,
            //    less noisy) asphalt where tyres run. Vertical in the tile = along z.
            var bands:Array = [20, 84];
            var bi:int;
            for (bi = 0; bi < bands.length; bi++)
            {
                c0 = int(bands[bi]);
                bmp.fillRect(new Rectangle(c0, 0, 24, size), scaleColor(0x6d7175, 1.06));
                for (j = 0; j < size; j += 2)
                {
                    for (i = 0; i < 24; i += 2)
                    {
                        bmp.fillRect(new Rectangle(c0 + i, j, 2, 2), scaleColor(0x6d7175, 1.05 + r() * 0.07));
                    }
                }
            }
            // 2) Repair patches: a darker re-laid rectangle with a faint seam.
            var px:int;
            var pw:int;
            var py:int;
            var ph:int;
            var p:int;
            for (p = 0; p < 2; p++)
            {
                px = p == 0 ? 12 : 86;
                py = p == 0 ? 66 : 16;
                pw = p == 0 ? 36 : 28;
                ph = p == 0 ? 22 : 18;
                bmp.fillRect(new Rectangle(px, py, pw, ph), scaleColor(0x6d7175, 0.87));
                bmp.fillRect(new Rectangle(px, py, pw, 1), scaleColor(0x6d7175, 0.96));
                bmp.fillRect(new Rectangle(px, py + ph - 1, pw, 1), scaleColor(0x6d7175, 0.74));
                bmp.fillRect(new Rectangle(px, py, 1, ph), scaleColor(0x6d7175, 0.78));
                for (j = 0; j < ph; j += 2)
                {
                    for (i = 0; i < pw; i += 2)
                    {
                        bmp.fillRect(new Rectangle(px + i, py + j, 2, 2), scaleColor(0x6d7175, 0.83 + r() * 0.1));
                    }
                }
            }
            // 3) Oil stains: a dark core with a lighter wet-looking rim.
            for (p = 0; p < 3; p++)
            {
                c0 = p == 0 ? 56 : (p == 1 ? 104 : 38);
                c1 = p == 0 ? 44 : (p == 1 ? 92 : 118);
                bmp.fillRect(new Rectangle(c0, c1, 14, 8), scaleColor(0x6d7175, 0.72));
                bmp.fillRect(new Rectangle(c0 + 2, c1 + 2, 10, 4), scaleColor(0x6d7175, 0.62));
                bmp.fillRect(new Rectangle(c0 + 4, c1 + 3, 5, 2), scaleColor(0x6d7175, 0.55));
            }
            // 4) Two hairline cracks as 1 px staircases.
            for (p = 0; p < 2; p++)
            {
                c0 = p == 0 ? 26 : 96;
                c1 = p == 0 ? 8 : 56;
                for (i = 0; i < 30 - p * 8; i++)
                {
                    bmp.fillRect(new Rectangle(c0 + i, c1 + int(i * 0.7), 1, 1), scaleColor(0x6d7175, 0.66));
                    bmp.fillRect(new Rectangle(c0 + i + 3, c1 + int(i * 0.7) + 9, 1, 2), scaleColor(0x6d7175, 0.72));
                }
            }
            return tiled(bmp, Texture.RepeatWrapping);
        }

        // Sidewalk concrete: pale slabs with expansion joints every ~2 m. The uv
        // supplied by CityGeo.addFlatRing is world metres * uvScale, so one tile
        // here is `uvScale`-dependent; the builder passes 1/4 (a tile is 4 m).
        public static function sidewalk():Texture
        {
            // 128 px over 4 m (the builder's uvScale is 1/4) = 32 px/m. 64 px was
            // 16 px/m, and at a walking camera the expansion joint was thinner than
            // one screen pixel: the pavement read as one blank surface.
            var size:int = 128;
            // CONCRETE, not chalk (README "光照平衡"): 0xc4c0b6 rendered the pavement
            // brighter than the road it borders. 0x8a8882 is still a pale warm
            // grey -- the joints and slab tints below are derived from it -- but it
            // now sits at the reference's pavement/road relationship instead of
            // above it.
            var bmp:BitmapData = new BitmapData(size, size, false, 0x7e7c76);
            var r:Function = rng(0x51deb0);
            var i:int;
            var j:int;

            // Two slabs per tile (2 m each), each with its own tint: real concrete
            // slabs are poured separately and never match.
            var slab:int = size >> 1;
            var sx:int;
            var sy:int;
            for (sy = 0; sy < 2; sy++)
            {
                for (sx = 0; sx < 2; sx++)
                {
                    var k:Number = 0.96 + r() * 0.08;
                    bmp.fillRect(new Rectangle(sx * slab, sy * slab, slab, slab), scaleColor(0x7e7c76, k));
                }
            }

            // Grain: 4 px cells, +-7%. Concrete is never flat, and this is the term
            // that survives minification as an even tone rather than as noise.
            for (j = 0; j < size; j += 4)
            {
                for (i = 0; i < size; i += 4)
                {
                    bmp.fillRect(new Rectangle(i, j, 4, 4), scaleColor(0x7e7c76, 0.93 + r() * 0.14));
                }
            }

            // Re-pour the slab tint on the second pass (above it was drowned) by
            // darkening one slab, then draw the joints on top.
            bmp.fillRect(new Rectangle(0, 0, slab, slab), scaleColor(0x7e7c76, 0.97));

            // Joint tones scaled with the base: an unscaled 0x8d8b84 joint on a
            // darker slab would read as a pale line drawn on top of the pavement.
            var joint:uint = 0x5c5a56;
            bmp.fillRect(new Rectangle(0, 0, size, 2), joint);
            bmp.fillRect(new Rectangle(0, 0, 2, size), joint);
            bmp.fillRect(new Rectangle(0, slab, size, 2), joint);
            bmp.fillRect(new Rectangle(slab, 0, 2, size), joint);
            // Shadow line under each joint: the joint is a groove, not a drawn line.
            bmp.fillRect(new Rectangle(0, 2, size, 1), 0x6e6c68);
            bmp.fillRect(new Rectangle(slab, 2, 2, 1), 0x6e6c68);
            return tiled(bmp, Texture.RepeatWrapping);
        }

        public static function park():Texture
        {
            var size:int = 64;
            var bmp:BitmapData = new BitmapData(size, size, false, 0x5a7546);
            var r:Function = rng(0x9a4b1e);
            var i:int;
            var j:int;
            for (j = 0; j < size; j += 4)
            {
                for (i = 0; i < size; i += 4)
                {
                    bmp.fillRect(new Rectangle(i, j, 4, 4), scaleColor(0x5a7546, 0.86 + r() * 0.3));
                }
            }
            return tiled(bmp, Texture.RepeatWrapping);
        }

        // One roof period is 24 m of roof (CityBuilder passes this to addRoofCap
        // as the uvScale).
        public static const ROOF_UV:Number = 1 / 24;

        // Flat roof tile: ONE 24 m period of tar-and-gravel membrane -- four 6 m
        // strips with lap seams, ballast grain, damp patches and four roof drains.
        // Why it exists: from the Empire State deck (presets 3/5/6) a third of the
        // frame is roof caps, and before this every capped polygon was the same
        // flat 0x6f6e66, so the city read as one uniform grey sheet from the air.
        public static function roof():Texture
        {
            var size:int = 256;
            var base:uint = 0x74736b;
            var bmp:BitmapData = new BitmapData(size, size, false, base);
            var r:Function = rng(0x7a0f5c11);
            var i:int;
            var j:int;
            var sw:int = size / 4;
            var s:int;
            // Membrane strips (6 m each): slightly different tone, a 2 px dark lap
            // seam and a 1 px highlight beside it.
            for (s = 0; s < 4; s++)
            {
                var x0:int = s * sw;
                var tone:Number = 0.93 + ((s * 37) % 10) * 0.012;
                for (j = 0; j < size; j += 2)
                {
                    for (i = 0; i < sw; i += 2)
                    {
                        bmp.fillRect(new Rectangle(x0 + i, j, 2, 2), scaleColor(base, tone * (0.88 + r() * 0.24)));
                    }
                }
                bmp.fillRect(new Rectangle(x0, 0, 2, size), scaleColor(base, 0.6));
                if (x0 + 2 < size) bmp.fillRect(new Rectangle(x0 + 2, 0, 1, size), scaleColor(base, 1.08));
            }
            // Cross laps every 6 m, offset so they do not sit on a strip seam.
            for (s = 0; s < 4; s++) bmp.fillRect(new Rectangle(0, s * sw + 9, size, 1), scaleColor(base, 0.76));
            // Damp / patched rectangles with an elliptical fade.
            var patches:Array = [[16, 28, 72, 54, 0.8], [148, 118, 86, 68, 0.84],
                                 [90, 194, 60, 46, 0.87], [184, 20, 46, 32, 0.9]];
            var p:int;
            for (p = 0; p < patches.length; p++)
            {
                var pat:Array = patches[p];
                var px:int = int(pat[0]);
                var py:int = int(pat[1]);
                var pw:int = int(pat[2]);
                var ph:int = int(pat[3]);
                var pk:Number = Number(pat[4]);
                for (j = 0; j < ph; j += 2)
                {
                    for (i = 0; i < pw; i += 2)
                    {
                        var u:Number = (i + 1 - pw * 0.5) / (pw * 0.5);
                        var v:Number = (j + 1 - ph * 0.5) / (ph * 0.5);
                        var d:Number = u * u + v * v;
                        if (d > 1) continue;
                        var kk:Number = pk + (1 - pk) * d;
                        bmp.fillRect(new Rectangle(px + i, py + j, 2, 2), scaleColor(base, kk * (0.9 + r() * 0.16)));
                    }
                }
            }
            // Roof drains: a dark grate with a lighter inner square.
            var drains:Array = [[40, 208], [200, 168], [120, 60], [232, 232]];
            for (p = 0; p < drains.length; p++)
            {
                var dx:int = int(drains[p][0]);
                var dy:int = int(drains[p][1]);
                bmp.fillRect(new Rectangle(dx, dy, 6, 6), scaleColor(base, 0.5));
                bmp.fillRect(new Rectangle(dx + 2, dy + 2, 2, 2), scaleColor(base, 0.74));
            }
            return tiled(bmp, Texture.RepeatWrapping);
        }

        // Additive ground pool under a street lamp: a RADIAL BRIGHTNESS ramp in
        // RGB with opaque alpha. Why not an alpha mask: the unlit shader is
        // color *= t.rgb, alpha *= t.a, and a white-with-alpha BitmapData mask
        // came back transparent everywhere -- the disc added nothing (A/B PROBE:
        // the same material with map=null drew a solid disc; with the alpha-mask
        // map it vanished; an opaque RGB ramp was visible at once). The exact
        // mechanism of that upload path was not chased further; a grey ramp with
        // alpha 0xFF sidesteps it: additive is (sourceAlpha, one), so the fragment
        // adds uColor * ramp * uOpacity and the rim (ramp 0) adds nothing.
        // 64 px over a 7.5 m radius is 23 cm a texel, finer than the eye resolves
        // a smooth falloff.
        public static function lampPool():Texture
        {
            var size:int = 64;
            var bmp:BitmapData = new BitmapData(size, size, false, 0x000000);
            var i:int;
            var j:int;
            for (j = 0; j < size; j += 2)
            {
                for (i = 0; i < size; i += 2)
                {
                    var dx:Number = (i + 1) / size * 2 - 1;
                    var dy:Number = (j + 1) / size * 2 - 1;
                    var d:Number = Math.sqrt(dx * dx + dy * dy);
                    if (d >= 1) continue;
                    var f:Number = 1 - d;
                    var v:int = int(f * f * 255 + 0.5);
                    if (v <= 0) continue;
                    bmp.fillRect(new Rectangle(i, j, 2, 2), (v << 16) | (v << 8) | v);
                }
            }
            // Same shape as contactShadow(): raw texels (NoColorSpace), clamp,
            // linear filter, no chain -- the 64x64 ramp needs no mip.
            var tex:Texture = new Texture(bmp);
            tex.wrapS = Texture.ClampToEdgeWrapping;
            tex.wrapT = Texture.ClampToEdgeWrapping;
            tex.magFilter = Texture.LinearFilter;
            tex.minFilter = Texture.LinearFilter;
            tex.generateMipmaps = false;
            return tex;
        }

        // ------------------------------------------------------------------- sky

        // An empty dome gradient. The COLOURS are SkyRig's job: it repaints these
        // 256 rows in place whenever the clock moves, so the file that owns the sun
        // also owns the sky rather than splitting "does the sky look right?" across
        // two classes.
        public static function sky():BitmapData
        {
            return new BitmapData(256, 256, false, 0x000000);
        }

        public static function mixColor(a:uint, b:uint, t:Number):uint
        {
            var ar:int = (a >> 16) & 0xff;
            var ag:int = (a >> 8) & 0xff;
            var ab:int = a & 0xff;
            var br:int = (b >> 16) & 0xff;
            var bg:int = (b >> 8) & 0xff;
            var bb:int = b & 0xff;
            var r:int = int(ar + (br - ar) * t);
            var g:int = int(ag + (bg - ag) * t);
            var bl:int = int(ab + (bb - ab) * t);
            return (r << 16) | (g << 8) | bl;
        }

        // ---- batch 19: street prop art -------------------------------------

        // The subway entrance atlas: the reference paints ONE 1024x1024 canvas
        // (street-props.js:102-118) and maps six planes into it with atlasPlane():
        // the green rail decal above the posts, the painted stairwell (the sidewalk
        // stays intact), the dark side bands, and the black "Subway" sign with its
        // white rule. Canvas fills and the linear gradient become fillRect rows
        // here; the lettering is a real TextField drawn through BitmapData.draw.
        public static function subwayAtlas():Texture
        {
            var W:int = 1024;
            var bmp:BitmapData = new BitmapData(W, W, true, 0x00000000);
            // fillRect on a TRANSPARENT BitmapData takes the colour's own alpha
            // (BitmapData_fillRect: a = color >> 24), so every fill here carries
            // 0xFF000000 -- the atlas background stays alpha 0 for alphaTest 0.1.
            var green:uint = 0xff254938;
            var x:int;
            for (x = 12; x < W; x += 32)
            {
                bmp.fillRect(new Rectangle(x, 0, 5, 256), green);
            }
            bmp.fillRect(new Rectangle(0, 57, W, 5), green);
            bmp.fillRect(new Rectangle(0, 211, W, 5), green);

            // Stairwell: linear gradient 272 -> 752 (#090d0c, .45 #252b2a, 1 #6b706c)
            // clipped to the rect (0, 264, 504, 496).
            var y:int;
            for (y = 264; y < 760; y += 2)
            {
                bmp.fillRect(new Rectangle(0, y, 504, 2), _stairRow(y));
            }
            // 15 treads: dark 5 px (alpha .8 -> .45) + light 2 px (alpha .015 -> .183),
            // each composited over whatever the row already holds.
            var i:int;
            for (i = 0; i < 15; i++)
            {
                var ty:Number = 290 + Math.pow(i / 14, 1.4) * 449;
                var inset:Number = 96 - i / 14 * 82;
                var ix:int = int(inset);
                var tw:int = int(504 - inset * 2);
                var j:int;
                var a:Number = 0.8 - i * 0.025;
                for (j = 0; j < 5; j++)
                {
                    var yy:int = int(ty) + j;
                    if (yy < 264 || yy >= 760) continue;
                    bmp.fillRect(new Rectangle(ix, yy, tw, 1),
                                 0xff000000 | mixColor(uint(bmp.getPixel32(250, yy)) & 0xffffff, 0x080d0b, a));
                }
                a = 0.015 + i * 0.012;
                for (j = 5; j < 7; j++)
                {
                    yy = int(ty) + j;
                    if (yy < 264 || yy >= 760) continue;
                    bmp.fillRect(new Rectangle(ix, yy, tw, 1),
                                 0xff000000 | mixColor(uint(bmp.getPixel32(250, yy)) & 0xffffff, 0xd2d7cd, a));
                }
            }
            // Dark side bands: trapezoids (0,264)-(105,264)-(14,760)-(0,760) and mirror.
            var sideCol:uint = 0xff18201c;
            for (y = 264; y < 760; y++)
            {
                var wl:int = int(105 + (14 - 105) * (y - 264) / (760 - 264));
                bmp.fillRect(new Rectangle(0, y, wl, 1), sideCol);
                bmp.fillRect(new Rectangle(504 - wl, y, wl, 1), sideCol);
            }

            // Sign panel: #111615 plate, #f2f1e8 rule, "Subway" bold 70 centred.
            bmp.fillRect(new Rectangle(520, 264, 504, 108), 0xff111615);
            bmp.fillRect(new Rectangle(534, 274, 476, 3), 0xfff2f1e8);
            _drawText(bmp, "Subway", 520, 264, 504, 108, "_sans", 70, true, 0xf2f1e8, 14);

            var tex:Texture = new Texture(bmp);
            tex.wrapS = Texture.ClampToEdgeWrapping;
            tex.wrapT = Texture.ClampToEdgeWrapping;
            tex.magFilter = Texture.LinearFilter;
            tex.minFilter = Texture.LinearMipmapLinearFilter;
            tex.generateMipmaps = true;
            tex.colorSpace = Texture.SRGBColorSpace;
            return tex;
        }

        // The food cart's menu board (reference street-props.js:158-190): cream
        // field, red header band with "HOT DOGS", the green sub-line, then the
        // painted bun / sausage / mustard squiggle.
        public static function cartMenu():Texture
        {
            var W:int = 512;
            var H:int = 256;
            var bmp:BitmapData = new BitmapData(W, H, false, 0xeee8d2);
            bmp.fillRect(new Rectangle(0, 0, W, 75), 0xb62920);
            _drawText(bmp, "HOT DOGS", 0, 0, W, 75, "_sans", 55, true, 0xfff5dc, 6);
            _drawText(bmp, "HALAL • PRETZELS", 0, 87, W, 48, "_sans", 35, true, 0x41634b, 0);
            _roundRect(bmp, 144, 158, 224, 58, 29, 0xd79a47);
            _roundRect(bmp, 151, 173, 210, 29, 14, 0x934121);
            // mustard: 5 px stroke of y = 187 + sin(x * 0.12) * 7, one sample per 7 px
            var x:int;
            for (x = 165; x <= 347; x++)
            {
                var xa:int = 165 + ((x - 165) / 7) * 7;
                var y0:Number = 187 + Math.sin(xa * 0.12) * 7;
                var y1:Number = 187 + Math.sin((xa + 7) * 0.12) * 7;
                var yf:Number = y0 + (y1 - y0) * ((x - xa) / 7);
                bmp.fillRect(new Rectangle(x, int(yf - 2.5 + 0.5), 1, 5), 0xefd551);
            }
            var tex:Texture = new Texture(bmp);
            tex.wrapS = Texture.ClampToEdgeWrapping;
            tex.wrapT = Texture.ClampToEdgeWrapping;
            tex.magFilter = Texture.LinearFilter;
            tex.minFilter = Texture.LinearMipmapLinearFilter;
            tex.generateMipmaps = true;
            tex.colorSpace = Texture.SRGBColorSpace;
            return tex;
        }

        // Street-name blade (street-details.js:30 createStreetSignBladeTexture):
        // a 256 x 64 canvas filled #0d6b3f, a 5 px white frame stroked on the
        // rect (4, 4, 248, 56), and "800 30px Inter/Arial" white text centred at
        // (128, 34). One label for every blade in the reference too.
        public static function streetBlade():Texture
        {
            var bmp:BitmapData = new BitmapData(256, 64, false, 0x0d6b3f);
            var white:uint = 0xffffff;
            // strokeRect(4, 4, 248, 56) with lineWidth 5: the stroke is centred on
            // the path, so the frame covers 1.5..6.5 (top/left) and the mirror of
            // that on the far edges. Integer rows/cols 2..6 and 250..254.
            bmp.fillRect(new Rectangle(2, 2, 253, 5), white);
            bmp.fillRect(new Rectangle(2, 57, 253, 5), white);
            bmp.fillRect(new Rectangle(2, 2, 5, 60), white);
            bmp.fillRect(new Rectangle(250, 2, 5, 60), white);
            // Canvas textBaseline "middle" at y = 34: a 30 px line is ~36 px
            // tall here, so the TextField's top sits at 34 - 18 = 16.
            _drawText(bmp, "5TH AVE \u00B7 42 ST", 0, 16, 256, 36, "_sans", 30, true, white, 0);
            var tex:Texture = new Texture(bmp);
            tex.wrapS = Texture.ClampToEdgeWrapping;
            tex.wrapT = Texture.ClampToEdgeWrapping;
            tex.magFilter = Texture.LinearFilter;
            tex.minFilter = Texture.LinearMipmapLinearFilter;
            tex.generateMipmaps = true;
            tex.colorSpace = Texture.SRGBColorSpace;
            return tex;
        }

        // Cast-iron tree grate. The reference's createTreeGrateMaterial is a
        // world-space procedural fill (tsl-materials.js:2000-2003):
        //   slots = smoothstep(0.35, 0.52, fract(r * 11))
        //   ribs  = smoothstep(0.25, 0.45, abs(sin(x*14) * cos(z*14)))
        //   mix(0x141312, 0x3b3936, max(slots, ribs))
        // There are no vertex colours here, so the same three lines are baked into
        // a 64 px bitmap sampled through the ring's uv, which CityGeo.addRing spans
        // over the outer diameter (1.64 m) in metres of the same pattern.
        public static function grate():Texture
        {
            var S:int = 64;
            var span:Number = 1.64;
            var bmp:BitmapData = new BitmapData(S, S, false, 0x141312);
            var j:int;
            var i:int;
            for (j = 0; j < S; j++)
            {
                var wz:Number = (j + 0.5) / S * span - span * 0.5;
                for (i = 0; i < S; i++)
                {
                    var wx:Number = (i + 0.5) / S * span - span * 0.5;
                    var r:Number = Math.sqrt(wx * wx + wz * wz);
                    var slots:Number = _sstep(0.35, 0.52, r * 11 - Math.floor(r * 11));
                    var ribs:Number = _sstep(0.25, 0.45, Math.abs(Math.sin(wx * 14) * Math.cos(wz * 14)));
                    var t:Number = slots > ribs ? slots : ribs;
                    bmp.fillRect(new Rectangle(i, j, 1, 1), mixColor(0x141312, 0x3b3936, t));
                }
            }
            var tex:Texture = new Texture(bmp);
            tex.wrapS = Texture.ClampToEdgeWrapping;
            tex.wrapT = Texture.ClampToEdgeWrapping;
            tex.magFilter = Texture.LinearFilter;
            tex.minFilter = Texture.LinearMipmapLinearFilter;
            tex.generateMipmaps = true;
            tex.colorSpace = Texture.SRGBColorSpace;
            return tex;
        }

        // ------------------------------------------------------------ content (batch 31)

        // Cloth weave for PedRender: a near-white 64 px thread grid that
        // multiplies the per-instance outfit colour (DynMesh iColor). Kept
        // subtle so skin, hair and shoes share the same batch without reading
        // as fabric.
        public static function pedCloth():Texture
        {
            var S:int = 64;
            var bmp:BitmapData = new BitmapData(S, S, false, 0xf2f2f2);
            var j:int;
            var i:int;
            for (j = 0; j < S; j++)
            {
                for (i = 0; i < S; i++)
                {
                    var warp:Number = (i % 2 == 0) ? 0.990 : 1.0;
                    var weft:Number = (j % 2 == 0) ? 0.992 : 1.0;
                    var n:Number = 0.985 + 0.015 * (((i * 7 + j * 13) & 15) / 15.0);
                    var c:int = int(warp * weft * n * 255);
                    if (c > 255) c = 255;
                    if (c < 0) c = 0;
                    bmp.fillRect(new Rectangle(i, j, 1, 1), 0xff000000 | (c << 16) | (c << 8) | c);
                }
            }
            return tiled(bmp, Texture.RepeatWrapping);
        }

        // Car paint: fine metallic flake + a clearcoat sheen band, applied to
        // every box face and multiplied by the per-instance body colour.
        public static function carPaint():Texture
        {
            var S:int = 64;
            var bmp:BitmapData = new BitmapData(S, S, false, 0xf8f8f8);
            var j:int;
            var i:int;
            for (j = 0; j < S; j++)
            {
                for (i = 0; i < S; i++)
                {
                    var n:Number = (((i * 73 + j * 51) & 255) / 255.0 - 0.5) * 0.030;
                    var band:Number = 0.012 * Math.sin((j / (S - 1)) * Math.PI);
                    var c:int = int((0.972 + n + band) * 255);
                    if (c > 255) c = 255;
                    if (c < 0) c = 0;
                    bmp.fillRect(new Rectangle(i, j, 1, 1), 0xff000000 | (c << 16) | (c << 8) | c);
                }
            }
            return tiled(bmp, Texture.RepeatWrapping);
        }

        // Car glass: diagonal sky streaks that read as reflected light on the
        // dark glasshouse; the instance colour still sets the window tint.
        public static function carGlass():Texture
        {
            var W:int = 64;
            var H:int = 64;
            var bmp:BitmapData = new BitmapData(W, H, false, 0xb8c4d0);
            var j:int;
            var i:int;
            for (j = 0; j < H; j++)
            {
                for (i = 0; i < W; i++)
                {
                    var t:Number = (i + j * 0.55) / (W + H * 0.55);
                    var s:Number = 0.74 + 0.22 * Math.sin(t * 6.2831853) * Math.sin(t * 6.2831853);
                    var streak:Number = 0.10 * _sstep(0.72, 0.98, Math.sin(t * 19.0));
                    var v:Number = s + streak;
                    if (v > 1) v = 1;
                    var r:int = int(v * 225);
                    var g:int = int(v * 235);
                    var b:int = int(v * 248);
                    bmp.fillRect(new Rectangle(i, j, 1, 1), 0xff000000 | (r << 16) | (g << 8) | b);
                }
            }
            return tiled(bmp, Texture.RepeatWrapping);
        }

        // Tyre tread: the wheel batch's colour is near black, so the map is a
        // mid-grey banded strip that becomes a faint tread pattern after multiply.
        public static function tireTread():Texture
        {
            var S:int = 64;
            var bmp:BitmapData = new BitmapData(S, S, false, 0xc4c4c4);
            var j:int;
            var i:int;
            for (j = 0; j < S; j++)
            {
                for (i = 0; i < S; i++)
                {
                    var band:Number = (j % 8 < 3) ? 0.68 : ((j % 8 == 3) ? 0.84 : 1.0);
                    var chev:Number = ((i + ((j / 8 | 0) % 2) * 4) % 8 < 3) ? 0.88 : 1.0;
                    var c:int = int(band * chev * 210);
                    bmp.fillRect(new Rectangle(i, j, 1, 1), 0xff000000 | (c << 16) | (c << 8) | c);
                }
            }
            return tiled(bmp, Texture.RepeatWrapping);
        }

        // Taxi door decal (controllers.js:137-170 createTaxiDoorDecalTexture):
        // 256x128 yellow plate, black T&LC circle, NYC TAXI / medallion / fare.
        public static function taxiDoor():Texture
        {
            var W:int = 256;
            var H:int = 128;
            var bmp:BitmapData = new BitmapData(W, H, false, 0xffbe14);
            // T&LC circle: 42 px radius centred at (58, 64).
            var row:int;
            for (row = 0; row < 85; row++)
            {
                var yy:Number = row + 0.5 - 42.5;
                var half:Number = Math.sqrt(42 * 42 - yy * yy);
                if (half > 0)
                    bmp.fillRect(new Rectangle(58 - half, 22 + row, half * 2, 1), 0x111317);
            }
            _drawText(bmp, "T", 22, 22, 72, 84, "_sans", 44, true, 0xffbe14, 0);
            _drawText(bmp, "NYC TAXI", 102, 24, 150, 36, "_sans", 26, true, 0x111317, 0);
            _drawText(bmp, "7Y48 \u00B7 MEDALLION", 102, 56, 150, 24, "_sans", 13, true, 0x111317, 0);
            _drawText(bmp, "$3.00 INITIAL FARE", 102, 82, 150, 22, "_sans", 12, false, 0x111317, 0);
            var tex:Texture = new Texture(bmp);
            tex.wrapS = Texture.ClampToEdgeWrapping;
            tex.wrapT = Texture.ClampToEdgeWrapping;
            tex.magFilter = Texture.LinearFilter;
            tex.minFilter = Texture.LinearMipmapLinearFilter;
            tex.generateMipmaps = true;
            tex.colorSpace = Texture.SRGBColorSpace;
            return tex;
        }

        // NY Empire Gold plate (controllers.js:174-202): yellow field, dark blue
        // header, "7Y48" medallion number.
        public static function nyPlate():Texture
        {
            var W:int = 256;
            var H:int = 128;
            var bmp:BitmapData = new BitmapData(W, H, false, 0xffb81c);
            bmp.fillRect(new Rectangle(6, 6, 244, 24), 0x0d2244);
            _drawText(bmp, "NEW YORK", 0, 4, W, 28, "_sans", 15, true, 0xffb81c, 0);
            _drawText(bmp, "7Y48", 0, 28, W, 58, "_sans", 48, true, 0x0d2244, 0);
            _drawText(bmp, "NYC T&LC", 0, 94, W, 24, "_sans", 13, true, 0x0d2244, 0);
            var tex:Texture = new Texture(bmp);
            tex.wrapS = Texture.ClampToEdgeWrapping;
            tex.wrapT = Texture.ClampToEdgeWrapping;
            tex.magFilter = Texture.LinearFilter;
            tex.minFilter = Texture.LinearMipmapLinearFilter;
            tex.generateMipmaps = true;
            tex.colorSpace = Texture.SRGBColorSpace;
            return tex;
        }

        // MTA bus destination sign (traffic.js CanvasTexture): amber LED text on
        // a black rollsign.
        public static function busDest():Texture
        {
            var W:int = 256;
            var H:int = 64;
            var bmp:BitmapData = new BitmapData(W, H, false, 0x080b0f);
            bmp.fillRect(new Rectangle(3, 3, W - 6, 2), 0xff9d1c);
            bmp.fillRect(new Rectangle(3, H - 5, W - 6, 2), 0xff9d1c);
            _drawText(bmp, "M15  CITY HALL", 0, 14, W, 36, "_sans", 24, true, 0xffb23c, 0);
            var tex:Texture = new Texture(bmp);
            tex.wrapS = Texture.ClampToEdgeWrapping;
            tex.wrapT = Texture.ClampToEdgeWrapping;
            tex.magFilter = Texture.LinearFilter;
            tex.minFilter = Texture.LinearMipmapLinearFilter;
            tex.generateMipmaps = true;
            tex.colorSpace = Texture.SRGBColorSpace;
            return tex;
        }

        // Player helicopter livery band: navy field, gold ribbon, white N-number.
        public static function heliDecal():Texture
        {
            var W:int = 256;
            var H:int = 64;
            var bmp:BitmapData = new BitmapData(W, H, false, 0x132c58);
            bmp.fillRect(new Rectangle(0, 44, W, 12), 0xc79a3a);
            bmp.fillRect(new Rectangle(0, 58, W, 6), 0x8f1f1f);
            _drawText(bmp, "N360NY", 0, 8, W, 38, "_sans", 30, true, 0xf4f7fb, 0);
            var tex:Texture = new Texture(bmp);
            tex.wrapS = Texture.ClampToEdgeWrapping;
            tex.wrapT = Texture.ClampToEdgeWrapping;
            tex.magFilter = Texture.LinearFilter;
            tex.minFilter = Texture.LinearMipmapLinearFilter;
            tex.generateMipmaps = true;
            tex.colorSpace = Texture.SRGBColorSpace;
            return tex;
        }

        // ==================================================================
        // Shanghai dynamic entities (shdyn- materials): cars, taxis, buses,
        // boats, drones, helicopters, sightseeing planes and pedestrians.
        // All cached singletons so classes share one Texture (and its mip chain).

        private static var _shTex:Object = {};

        private static function _clamped(bmp:BitmapData):Texture
        {
            var tex:Texture = new Texture(bmp);
            tex.wrapS = Texture.ClampToEdgeWrapping;
            tex.wrapT = Texture.ClampToEdgeWrapping;
            tex.magFilter = Texture.LinearFilter;
            tex.minFilter = Texture.LinearMipmapLinearFilter;
            tex.generateMipmaps = true;
            tex.colorSpace = Texture.SRGBColorSpace;
            return tex;
        }

        private static function _spriteTex(bmp:BitmapData):Texture
        {
            // Raw RGBA texels for UNLIT_FS (t.rgb * iColor, alpha = t.a * uOpacity).
            var tex:Texture = new Texture(bmp);
            tex.wrapS = Texture.ClampToEdgeWrapping;
            tex.wrapT = Texture.ClampToEdgeWrapping;
            tex.magFilter = Texture.LinearFilter;
            tex.minFilter = Texture.LinearMipmapLinearFilter;
            tex.generateMipmaps = true;
            return tex;
        }

        private static function _disc(bmp:BitmapData, cx:Number, cy:Number, r:Number, col:uint):void
        {
            var y0:int = int(Math.floor(cy - r)), y1:int = int(Math.ceil(cy + r));
            var x0:int = int(Math.floor(cx - r)), x1:int = int(Math.ceil(cx + r));
            var yy:int, xx:int;
            for (yy = y0; yy <= y1; yy++) {
                var dy:Number = yy + 0.5 - cy;
                if (dy * dy > r * r) continue;
                var half:Number = Math.sqrt(r * r - dy * dy);
                bmp.fillRect(new Rectangle(cx - half, yy, half * 2, 1), col);
            }
        }

        private static function _triIn(px:Number, py:Number, x0:Number, y0:Number,
                                       x1:Number, y1:Number, x2:Number, y2:Number):Boolean
        {
            var a:Number = (px - x1) * (y0 - y1) - (x0 - x1) * (py - y1);
            var b:Number = (px - x2) * (y1 - y2) - (x1 - x2) * (py - y2);
            var c:Number = (px - x0) * (y2 - y0) - (x2 - x0) * (py - y0);
            var hasNeg:Boolean = (a < 0 || b < 0 || c < 0);
            var hasPos:Boolean = (a > 0 || b > 0 || c > 0);
            return !(hasNeg && hasPos);
        }

        private static function _star(bmp:BitmapData, cx:Number, cy:Number, R:Number, rot:Number, col:uint):void
        {
            var r:Number = R * 0.381966;
            var xs:Array = [], ys:Array = [];
            var k:int;
            for (k = 0; k < 10; k++) {
                var a:Number = rot + k * 0.62831853;
                var rr:Number = (k % 2 == 0) ? R : r;
                xs.push(cx + Math.cos(a) * rr);
                ys.push(cy + Math.sin(a) * rr);
            }
            for (k = 0; k < 10; k++) {
                var k1:int = (k + 1) % 10;
                var x0:Number = xs[k], y0:Number = ys[k], x1:Number = xs[k1], y1:Number = ys[k1];
                var minX:int = int(Math.floor(Math.min(cx, Math.min(x0, x1))));
                var maxX:int = int(Math.ceil(Math.max(cx, Math.max(x0, x1))));
                var minY:int = int(Math.floor(Math.min(cy, Math.min(y0, y1))));
                var maxY:int = int(Math.ceil(Math.max(cy, Math.max(y0, y1))));
                for (var yy:int = minY; yy <= maxY; yy++) {
                    for (var xx:int = minX; xx <= maxX; xx++) {
                        if (_triIn(xx + 0.5, yy + 0.5, cx, cy, x0, y0, x1, y1)) {
                            bmp.fillRect(new Rectangle(xx, yy, 1, 1), col);
                        }
                    }
                }
            }
        }

        // 5-spoke alloy wheel cap (radial disc UV on SHAPE_CYL_X caps): chrome lip,
        // machined spokes with bevel highlights, dark brake rotor gaps, lug nuts.
        public static function hubAlloy():Texture
        {
            if (_shTex.hubAlloy != null) return _shTex.hubAlloy as Texture;
            var S:int = 64;
            var bmp:BitmapData = new BitmapData(S, S, false, 0x2a2d33);
            for (var j:int = 0; j < S; j++) {
                for (var i:int = 0; i < S; i++) {
                    var dx:Number = (i + 0.5 - 32) / 31.0, dy:Number = (j + 0.5 - 32) / 31.0;
                    var r:Number = Math.sqrt(dx * dx + dy * dy);
                    if (r > 1.0) continue;
                    var c:int;
                    if (r > 0.86) {
                        var lip:Number = 0.80 + 0.16 * (-dy * 0.6 + dx * 0.4);
                        c = int(Math.max(0.55, Math.min(1.0, lip)) * 238);
                    } else if (r > 0.78) {
                        c = 48;
                    } else {
                        var a:Number = Math.atan2(dy, dx);
                        var arcDist:Number = Math.abs(Math.atan2(Math.sin(a * 5.0), Math.cos(a * 5.0)) / 5.0) * r;
                        var spokeW:Number = 0.072 + (1.0 - r) * 0.03;
                        var bolt:Boolean = false;
                        if (r > 0.14 && r < 0.20) {
                            for (var b:int = 0; b < 5; b++) {
                                var ba:Number = b * 1.256637 + 0.628318;
                                var bx:Number = Math.cos(ba) * 0.17, by:Number = Math.sin(ba) * 0.17;
                                if ((dx - bx) * (dx - bx) + (dy - by) * (dy - by) < 0.00055) bolt = true;
                            }
                        }
                        if (bolt) c = 64;
                        else if (arcDist < spokeW || r < 0.21) {
                            c = int(198 + 26 * (1.0 - arcDist / spokeW) - 18 * r);
                            if (arcDist > spokeW - 0.014 && r > 0.2) c = Math.min(246, c + 32);
                        } else {
                            var rings:Number = (int(r * 90) % 2 == 0) ? 7 : 0;
                            c = 34 + int(r * 30) + rings;
                        }
                    }
                    bmp.fillRect(new Rectangle(i, j, 1, 1), 0xff000000 | (c << 16) | (c << 8) | c);
                }
            }
            var tex:Texture = _clamped(bmp);
            _shTex.hubAlloy = tex;
            return tex;
        }

        // Chinese blue general plate / green NEV plate (沪 = Shanghai).
        public static function shPlateBlue():Texture
        {
            if (_shTex.shPlateBlue != null) return _shTex.shPlateBlue as Texture;
            var W:int = 128, H:int = 32;
            var bmp:BitmapData = new BitmapData(W, H, false, 0x0e4398);
            for (var y:int = 0; y < H; y++) {
                var t:Number = y / (H - 1);
                bmp.fillRect(new Rectangle(0, y, W, 1), 0xff000000 | (mixColor(0x1c5cc4, 0x0b3276, t)));
            }
            bmp.fillRect(new Rectangle(2, 2, W - 4, 2), 0xf4f8ff);
            bmp.fillRect(new Rectangle(2, H - 4, W - 4, 2), 0xf4f8ff);
            bmp.fillRect(new Rectangle(2, 2, 2, H - 4), 0xf4f8ff);
            bmp.fillRect(new Rectangle(W - 4, 2, 2, H - 4), 0xf4f8ff);
            _drawText(bmp, "\u6caaA\u00B78D628", 0, 3, W, 26, "_sans", 21, true, 0xffffff, 0);
            var tex:Texture = _clamped(bmp);
            _shTex.shPlateBlue = tex;
            return tex;
        }

        public static function shPlateGreen():Texture
        {
            if (_shTex.shPlateGreen != null) return _shTex.shPlateGreen as Texture;
            var W:int = 128, H:int = 32;
            var bmp:BitmapData = new BitmapData(W, H, false, 0xe6f7e6);
            for (var y:int = 0; y < H; y++) {
                bmp.fillRect(new Rectangle(0, y, W, 1), 0xff000000 | (mixColor(0xf1fcf1, 0xbfe6c5, y / (H - 1))));
            }
            bmp.fillRect(new Rectangle(2, 2, W - 4, 2), 0x1b7a43);
            bmp.fillRect(new Rectangle(2, H - 4, W - 4, 2), 0x1b7a43);
            bmp.fillRect(new Rectangle(2, 2, 2, H - 4), 0x1b7a43);
            bmp.fillRect(new Rectangle(W - 4, 2, 2, H - 4), 0x1b7a43);
            _drawText(bmp, "\u6caaAD62888", 0, 4, W, 24, "_sans", 20, true, 0x134e2e, 0);
            var tex:Texture = _clamped(bmp);
            _shTex.shPlateGreen = tex;
            return tex;
        }

        // Shanghai taxi door badge (dark green emblem plaque, cream + gold type).
        public static function shTaxiDoor():Texture
        {
            if (_shTex.shTaxiDoor != null) return _shTex.shTaxiDoor as Texture;
            var bmp:BitmapData = new BitmapData(128, 64, false, 0x0b5a4d);
            _roundRect(bmp, 0, 0, 128, 64, 10, 0xeef6f3);
            _roundRect(bmp, 4, 4, 120, 56, 8, 0x0e6656);
            bmp.fillRect(new Rectangle(12, 38, 104, 2), 0xd8b34a);
            _drawText(bmp, "\u4e0a\u6d77\u51fa\u79df", 4, 5, 120, 31, "_sans", 22, true, 0xffffff, 0);
            _drawText(bmp, "SHANGHAI TAXI", 4, 42, 120, 18, "_sans", 12, true, 0xf2d57e, 0);
            var tex:Texture = _clamped(bmp);
            _shTex.shTaxiDoor = tex;
            return tex;
        }

        // Roof taxi light box (ivory illuminated housing, green TAXI / 上海出租).
        public static function shTaxiSign():Texture
        {
            if (_shTex.shTaxiSign != null) return _shTex.shTaxiSign as Texture;
            var bmp:BitmapData = new BitmapData(128, 64, false, 0xf6f0d8);
            bmp.fillRect(new Rectangle(0, 0, 128, 4), 0x0d6b58);
            bmp.fillRect(new Rectangle(0, 60, 128, 4), 0x0d6b58);
            _drawText(bmp, "TAXI", 0, 2, 128, 38, "_sans", 30, true, 0x0d5e4d, 0);
            _drawText(bmp, "\u4e0a\u6d77", 0, 40, 128, 22, "_sans", 14, true, 0x0d5e4d, 0);
            var tex:Texture = _clamped(bmp);
            _shTex.shTaxiSign = tex;
            return tex;
        }

        // Front grille fascia / rear chrome strip for bumper overlay panels
        // (white iColor keeps chrome neutral on every body colour).
        public static function carFasciaFront():Texture
        {
            if (_shTex.carFasciaFront != null) return _shTex.carFasciaFront as Texture;
            var W:int = 128, H:int = 64;
            var bmp:BitmapData = new BitmapData(W, H, false, 0x24282e);
            _roundRect(bmp, 20, 13, 88, 35, 5, 0xd3dae2);
            _roundRect(bmp, 23, 16, 82, 29, 4, 0x11151a);
            for (var y:int = 19; y < 44; y += 5) {
                bmp.fillRect(new Rectangle(24, y, 80, 1), 0x9ba6b3);
            }
            for (var x:int = 26; x < 104; x += 4) {
                for (var y2:int = 17; y2 < 44; y2 += 3) {
                    bmp.fillRect(new Rectangle(x, y2, 1, 1), 0x3b434d);
                }
            }
            _disc(bmp, 64, 30.5, 7.5, 0xe4eaf1);
            _disc(bmp, 64, 30.5, 5.2, 0x2b3440);
            bmp.fillRect(new Rectangle(61, 29, 6, 3), 0xd8e0e8);
            // Fog lamp chrome bezels at lower corners
            _roundRect(bmp, 5, 46, 18, 10, 3, 0xb8c2cc);
            _roundRect(bmp, 8, 48, 12, 6, 2, 0x4c5864);
            _roundRect(bmp, 105, 46, 18, 10, 3, 0xb8c2cc);
            _roundRect(bmp, 108, 48, 12, 6, 2, 0x4c5864);
            var tex:Texture = _clamped(bmp);
            _shTex.carFasciaFront = tex;
            return tex;
        }

        public static function carFasciaRear():Texture
        {
            if (_shTex.carFasciaRear != null) return _shTex.carFasciaRear as Texture;
            var W:int = 128, H:int = 64;
            var bmp:BitmapData = new BitmapData(W, H, false, 0x25292f);
            bmp.fillRect(new Rectangle(12, 19, 104, 4), 0xd6dde6);
            bmp.fillRect(new Rectangle(12, 23, 104, 1), 0x8d98a4);
            _roundRect(bmp, 6, 48, 20, 7, 2, 0x8e1a16);
            _roundRect(bmp, 102, 48, 20, 7, 2, 0x8e1a16);
            var tex:Texture = _clamped(bmp);
            _shTex.carFasciaRear = tex;
            return tex;
        }

        // LED matrix rollsign: amber dot-matrix text on black, punctuated by a
        // 3x3 LED dot mask so it reads as an LED sign rather than smooth text.
        public static function shBusDest():Texture
        {
            if (_shTex.shBusDest != null) return _shTex.shBusDest as Texture;
            var W:int = 256, H:int = 64;
            var bmp:BitmapData = new BitmapData(W, H, false, 0x090b0e);
            _drawText(bmp, "71 \u4e2d\u5c71\u4e1c\u4e00\u8def", 4, 12, W - 8, 42, "_sans", 25, true, 0xffae26, 0);
            for (var y:int = 0; y < H; y++) {
                for (var x:int = 0; x < W; x++) {
                    if (x % 3 == 2 || y % 3 == 2) bmp.fillRect(new Rectangle(x, y, 1, 1), 0xff090b0e);
                }
            }
            var tex:Texture = _clamped(bmp);
            _shTex.shBusDest = tex;
            return tex;
        }

        // Bus side window band (dark rubber seals + sky-reflective glass +
        // passenger silhouettes) and matching night interior emissive map.
        public static function busWindowBand():Texture
        {
            if (_shTex.busWin != null) return _shTex.busWin as Texture;
            var tex:Texture = _windowBand(false, false);
            _shTex.busWin = tex;
            return tex;
        }
        public static function busWindowGlow():Texture
        {
            if (_shTex.busWinGlow != null) return _shTex.busWinGlow as Texture;
            var tex:Texture = _windowBand(false, true);
            _shTex.busWinGlow = tex;
            return tex;
        }
        public static function shipCabinWall():Texture
        {
            if (_shTex.shipWall != null) return _shTex.shipWall as Texture;
            var tex:Texture = _windowBand(true, false);
            _shTex.shipWall = tex;
            return tex;
        }
        public static function shipCabinGlow():Texture
        {
            if (_shTex.shipGlow != null) return _shTex.shipGlow as Texture;
            var tex:Texture = _windowBand(true, true);
            _shTex.shipGlow = tex;
            return tex;
        }

        private static function _windowBand(isShip:Boolean, glow:Boolean):Texture
        {
            var W:int = 512, H:int = 64;
            var cols:int = isShip ? 16 : 8;
            var pitch:Number = W / cols;
            var winW:int = isShip ? 24 : int(pitch - 9);
            var winH:int = isShip ? 30 : 48;
            var winY:int = isShip ? 16 : 8;
            var bg:uint = glow ? 0x000000 : (isShip ? 0xe9ecf0 : 0x1a2028);
            var bmp:BitmapData = new BitmapData(W, H, false, bg);
            if (!glow && isShip) {
                bmp.fillRect(new Rectangle(0, 2, W, 2), 0xd3d8df);
                bmp.fillRect(new Rectangle(0, H - 3, W, 2), 0xd0d6dd);
            }
            for (var c:int = 0; c < cols; c++) {
                var wx:Number = c * pitch + (pitch - winW) * 0.5;
                var hasPax:Boolean = isShip ? ((c * 7 + 3) % 11 == 2 || (c * 5 + 1) % 13 == 4) : ((c == 1 || c == 4 || c == 6));
                var litState:int = 2; // 2 bright warm, 1 dim, 0 dark cabin (ships only)
                if (isShip) {
                    var hsh:int = (c * 2654435761) & 255;
                    litState = (hsh < 176) ? 2 : ((hsh < 222) ? 1 : 0);
                }
                if (glow) {
                    if (!isShip || litState > 0) {
                        var topC:uint = litState == 2 ? 0xffe5b4 : 0x9a6e34;
                        var botC:uint = litState == 2 ? 0xefb55d : 0x5c3f1c;
                        for (var yy:int = 0; yy < winH; yy++) {
                            var col:uint = 0xff000000 | mixColor(topC, botC, yy / winH);
                            bmp.fillRect(new Rectangle(wx, winY + yy, winW, 1), col);
                        }
                        if (hasPax) {
                            _disc(bmp, wx + winW * 0.52, winY + winH * 0.42, isShip ? 4.2 : 7.0, 0x2e2419);
                            _roundRect(bmp, wx + winW * 0.52 - (isShip ? 7 : 12), winY + winH * 0.42 + (isShip ? 3 : 5), isShip ? 14 : 24, isShip ? 12 : 22, 4, 0x2e2419);
                        }
                    }
                } else {
                    // Metal frame for ship windows, rubber gasket for bus windows
                    var frameC:uint = isShip ? 0xb4bcc6 : 0x0e1319;
                    bmp.fillRect(new Rectangle(wx - 2, winY - 2, winW + 4, winH + 4), frameC);
                    for (var y2:int = 0; y2 < winH; y2++) {
                        var t:Number = y2 / (winH - 1);
                        bmp.fillRect(new Rectangle(wx, winY + y2, winW, 1), 0xff000000 | mixColor(0x7391aa, 0x233344, t));
                    }
                    // Diagonal sky-reflection streak
                    for (var s:int = -6; s < 6; s++) {
                        var sy:int = int(winY + winH * 0.45 + s);
                        if (sy >= winY && sy < winY + winH) {
                            bmp.fillRect(new Rectangle(wx + 2, sy, winW - 4, 1), 0x8aa7bf);
                        }
                    }
                    if (hasPax) {
                        _disc(bmp, wx + winW * 0.52, winY + winH * 0.42, isShip ? 4.2 : 7.0, 0x141b23);
                        _roundRect(bmp, wx + winW * 0.52 - (isShip ? 7 : 12), winY + winH * 0.42 + (isShip ? 3 : 5), isShip ? 14 : 24, isShip ? 12 : 22, 4, 0x141b23);
                    }
                }
            }
            return _clamped(bmp);
        }

        // Riveted / welded hull plating (neutral near-white so iColor tints it)
        public static function shipHull():Texture
        {
            if (_shTex.shipHull != null) return _shTex.shipHull as Texture;
            var S:int = 128;
            var bmp:BitmapData = new BitmapData(S, S, false, 0xf3f3f2);
            for (var y:int = 0; y < S; y++) {
                var strake:int = y >> 4;
                for (var x:int = 0; x < S; x++) {
                    var v:int = 242;
                    if (y % 16 == 0) v = 218;
                    else if (y % 16 == 1) v = 249;
                    var off:int = (strake % 2 == 1) ? 16 : 0;
                    if ((x + off) % 32 == 0 && y % 16 != 0) v = 214;
                    // faint vertical weathering streaks
                    var st:int = (x * 73 + 19) & 31;
                    if (st == 0) v -= 5;
                    v = Math.max(180, Math.min(255, v));
                    bmp.fillRect(new Rectangle(x, y, 1, 1), 0xff000000 | (v << 16) | (v << 8) | v);
                }
            }
            var tex:Texture = tiled(bmp, Texture.RepeatWrapping);
            _shTex.shipHull = tex;
            return tex;
        }

        // Teak deck planks running fore-and-aft (caulk seams along u, staggered butts).
        public static function woodDeck():Texture
        {
            if (_shTex.woodDeck != null) return _shTex.woodDeck as Texture;
            var S:int = 128;
            var bmp:BitmapData = new BitmapData(S, S, false, 0xa77a4e);
            for (var p:int = 0; p < 8; p++) {
                var tone:Number = 0.90 + ((p * 37) % 17) / 100.0;
                for (var y:int = 0; y < S; y++) {
                    for (var x:int = 0; x < S; x++) {
                        var c:int;
                        var butY:int = (y + p * 23) % 64;
                        if (x % 16 == 0 || butY == 0) c = 0x3b2919;
                        else {
                            var grain:Number = ((x * 13 + y * 7 + p * 29) & 15) / 15.0 * 0.06 - 0.03;
                            var k:Number = tone + grain;
                            var r:int = Math.min(255, int(172 * k));
                            var g:int = Math.min(255, int(126 * k));
                            var b:int = Math.min(255, int(82 * k));
                            c = 0xff000000 | (r << 16) | (g << 8) | b;
                        }
                        bmp.fillRect(new Rectangle(x, y, 1, 1), c);
                    }
                }
            }
            var tex:Texture = tiled(bmp, Texture.RepeatWrapping);
            _shTex.woodDeck = tex;
            return tex;
        }

        public static function shipNameCruise():Texture
        {
            if (_shTex.shipNameC != null) return _shTex.shipNameC as Texture;
            var bmp:BitmapData = new BitmapData(256, 64, false, 0xf3f6fa);
            bmp.fillRect(new Rectangle(0, 0, 256, 4), 0x184a8a);
            bmp.fillRect(new Rectangle(0, 60, 256, 4), 0x184a8a);
            _drawText(bmp, "\u9ec4\u6d66\u6c5f\u6e38\u89c8", 0, 3, 256, 40, "_sans", 28, true, 0x143e78, 0);
            _drawText(bmp, "HUANGPU CRUISE", 0, 44, 256, 16, "_sans", 11, true, 0x2b5b9c, 0);
            var tex:Texture = _clamped(bmp);
            _shTex.shipNameC = tex;
            return tex;
        }

        public static function shipNameFerry():Texture
        {
            if (_shTex.shipNameF != null) return _shTex.shipNameF as Texture;
            var bmp:BitmapData = new BitmapData(256, 64, false, 0xf3f6fa);
            bmp.fillRect(new Rectangle(0, 0, 256, 4), 0x158060);
            bmp.fillRect(new Rectangle(0, 60, 256, 4), 0x158060);
            _drawText(bmp, "\u4e0a\u6d77\u8f6e\u6e21", 0, 3, 256, 40, "_sans", 28, true, 0x126b52, 0);
            _drawText(bmp, "SHANGHAI FERRY", 0, 44, 256, 16, "_sans", 11, true, 0x1d8068, 0);
            var tex:Texture = _clamped(bmp);
            _shTex.shipNameF = tex;
            return tex;
        }

        // Five-starred red flag (五颗金星按朝向大星的标准排布)
        public static function cnFlag():Texture
        {
            if (_shTex.cnFlag != null) return _shTex.cnFlag as Texture;
            var bmp:BitmapData = new BitmapData(128, 64, false, 0xde2910);
            _star(bmp, 24, 20, 11.0, -Math.PI * 0.5, 0xffde00);
            _star(bmp, 40, 10, 4.0, Math.atan2(20 - 10, 24 - 40), 0xffde00);
            _star(bmp, 48, 19, 4.0, Math.atan2(20 - 19, 24 - 48), 0xffde00);
            _star(bmp, 48, 30, 4.0, Math.atan2(20 - 30, 24 - 48), 0xffde00);
            _star(bmp, 40, 38, 4.0, Math.atan2(20 - 38, 24 - 40), 0xffde00);
            var tex:Texture = _clamped(bmp);
            _shTex.cnFlag = tex;
            return tex;
        }

        // Sightseeing helicopter / seaplane livery band (crimson + gold cheatline).
        public static function heliLiverySh():Texture
        {
            if (_shTex.heliLivery != null) return _shTex.heliLivery as Texture;
            var bmp:BitmapData = new BitmapData(256, 64, false, 0xb51224);
            bmp.fillRect(new Rectangle(0, 46, 256, 7), 0xe0b64c);
            bmp.fillRect(new Rectangle(0, 55, 256, 3), 0xffffff);
            _drawText(bmp, "\u4e0a\u6d77\u901a\u822a", 10, 4, 150, 38, "_sans", 26, true, 0xffffff, 0);
            _drawText(bmp, "B-77SH", 154, 10, 96, 32, "_sans", 21, true, 0xffffff, 0);
            var tex:Texture = _clamped(bmp);
            _shTex.heliLivery = tex;
            return tex;
        }

        // Soft camera-facing drone LED orb (RGBA, hot core + Gaussian halo, zero quad edge)
        public static function glowOrb():Texture
        {
            if (_shTex.glowOrb != null) return _shTex.glowOrb as Texture;
            var S:int = 128;
            var bmp:BitmapData = new BitmapData(S, S, true, 0x00000000);
            for (var y:int = 0; y < S; y++) {
                for (var x:int = 0; x < S; x++) {
                    var dx:Number = (x + 0.5) / 64.0 - 1.0, dy:Number = (y + 0.5) / 64.0 - 1.0;
                    var r2:Number = dx * dx + dy * dy;
                    if (r2 > 1.0) continue;
                    var core:Number = Math.exp(-r2 * 30.0);
                    var halo:Number = Math.exp(-r2 * 7.0) * 0.52;
                    var I:Number = Math.min(1.0, core * 1.2 + halo);
                    // Force smooth zero at the r=1 circle so mip filtering never rings a square
                    var edge:Number = Math.max(0.0, Math.min(1.0, (1.0 - Math.sqrt(r2)) * 8.0));
                    I *= edge * edge * (3 - 2 * edge);
                    var c:int = int(I * 255);
                    var a:int = int(Math.min(1.0, I * 1.35) * 255);
                    bmp.fillRect(new Rectangle(x, y, 1, 1), (a << 24) | (c << 16) | (c << 8) | c);
                }
            }
            var tex:Texture = _spriteTex(bmp);
            _shTex.glowOrb = tex;
            return tex;
        }

        // Ship wake foam (RGBA, v=0 boat stern end -> v=1 far tail): prop wash centre
        // + two diverging Kelvin arms + frothy noise, fully transparent quad edges.
        public static function wakeFoam():Texture
        {
            if (_shTex.wakeFoam != null) return _shTex.wakeFoam as Texture;
            var S:int = 256;
            var bmp:BitmapData = new BitmapData(S, S, true, 0x00000000);
            for (var y:int = 0; y < S; y++) {
                var v:Number = (y + 0.5) / S; // bitmap top (v shader=1)? Note _spriteTex flipY: bitmap bottom = t=0.
                for (var x:int = 0; x < S; x++) {
                    // After flipY, texture coordinate t=0 is bitmap BOTTOM row (y=S-1).
                    // So parameter along wake from boat (t=0) to tail (t=1) is tv = 1 - vBmp:
                    var t:Number = 1.0 - (y + 0.5) / S;
                    var u:Number = (x + 0.5) / S;
                    var du:Number = u - 0.5;
                    // Noise (two cheap deterministic hash octaves)
                    var n1:Number = (((x * 73856093) ^ (y * 19349663)) & 255) / 255.0;
                    var n2:Number = (((((x >> 1) * 83492791) ^ ((y >> 1) * 2654435761)) & 255) / 255.0);
                    var froth:Number = 0.55 * n2 + 0.45 * n1;
                    var washW:Number = 0.055 + t * 0.16;
                    var wash:Number = Math.exp(-(du * du) / (washW * washW)) * Math.pow(Math.max(0.0, 1.0 - t), 1.25);
                    var armPos:Number = 0.05 + t * 0.38;
                    var armD:Number = Math.abs(Math.abs(du) - armPos);
                    var armW:Number = 0.022 + t * 0.018;
                    var arm:Number = Math.exp(-(armD * armD) / (armW * armW)) * Math.pow(Math.max(0.0, 1.0 - t), 0.85);
                    var I:Number = wash * (0.62 + 0.75 * froth) + arm * (0.45 + 0.85 * froth);
                    // Wide smooth fade at side edges (outer 22% each side), far tail AND stern inflow
                    // so no straight quad boundary is ever visible on water.
                    var edgeU:Number = Math.max(0.0, Math.min(1.0, Math.min(u, 1.0 - u) / 0.22));
                    edgeU = edgeU * edgeU * (3 - 2 * edgeU);
                    var tIn:Number = Math.max(0.0, Math.min(1.0, t / 0.06));
                    var tOut:Number = Math.max(0.0, Math.min(1.0, (1.0 - t) / 0.20));
                    I *= edgeU * (tIn * tIn * (3 - 2 * tIn)) * (tOut * tOut * (3 - 2 * tOut)) * 0.85;
                    I = Math.max(0.0, Math.min(1.0, I));
                    if (I < 0.004) continue;
                    var r:int = int(225 * I), g:int = int(242 * I), b:int = int(255 * I);
                    var a:int = int(Math.min(1.0, I * 1.15) * 255);
                    bmp.fillRect(new Rectangle(x, y, 1, 1), (a << 24) | (r << 16) | (g << 8) | b);
                }
            }
            var tex:Texture = _spriteTex(bmp);
            _shTex.wakeFoam = tex;
            return tex;
        }

        // Spinning rotor motion-blur disc (RGBA, NormalBlending): translucent ring
        // streaks and slightly darker outer blade-tip circle, alpha 0 at rim/corners.
        public static function rotorBlur():Texture
        {
            if (_shTex.rotorBlur != null) return _shTex.rotorBlur as Texture;
            var S:int = 128;
            var bmp:BitmapData = new BitmapData(S, S, true, 0x00000000);
            for (var y:int = 0; y < S; y++) {
                for (var x:int = 0; x < S; x++) {
                    var dx:Number = (x + 0.5 - 64) / 64.0, dy:Number = (y + 0.5 - 64) / 64.0;
                    var r:Number = Math.sqrt(dx * dx + dy * dy);
                    if (r < 0.06 || r > 0.5) continue;
                    var aIn:Number = Math.max(0.0, Math.min(1.0, (r - 0.06) / 0.05));
                    var aOut:Number = Math.max(0.0, Math.min(1.0, (0.5 - r) / 0.035));
                    var ang:Number = Math.atan2(dy, dx);
                    var streak:Number = 0.55 + 0.45 * Math.pow(Math.abs(Math.sin(ang * 3.0 + r * 4.0)), 3.0);
                    var tip:Number = (r > 0.462) ? 0.55 : 0.0;
                    var alpha:Number = (0.18 + 0.16 * streak + tip) * aIn * aOut;
                    var c:int = int(200 + 45 * streak);
                    bmp.fillRect(new Rectangle(x, y, 1, 1), (int(alpha * 255) << 24) | (c << 16) | (c << 8) | c);
                }
            }
            var tex:Texture = _spriteTex(bmp);
            _shTex.rotorBlur = tex;
            return tex;
        }

        // Round alloy wheel face for 2-triangle SHAPE_QUAD hubcaps (alphaTest 0.5):
        // transparent outside outer rim so quad corners never poke outside the tyre,
        // metallic lip + 5 twin-spokes + centre cap in crisp high contrast.
        public static function hubAlloyDisc():Texture
        {
            if (_shTex.hubDisc != null) return _shTex.hubDisc as Texture;
            var S:int = 128;
            var bmp:BitmapData = new BitmapData(S, S, true, 0x00000000);
            for (var y:int = 0; y < S; y++) {
                for (var x:int = 0; x < S; x++) {
                    var dx:Number = (x + 0.5 - 64) / 63.0, dy:Number = (y + 0.5 - 64) / 63.0;
                    var r:Number = Math.sqrt(dx * dx + dy * dy);
                    if (r > 0.985) continue;
                    var rr:int = 42, gg:int = 44, bb:int = 48; // dark brake pocket
                    if (r > 0.89) { rr = 222; gg = 226; bb = 232; }       // bright outer lip
                    else if (r > 0.82) { rr = 120; gg = 126; bb = 134; } // inner rim shadow
                    else if (r < 0.20) { rr = 214; gg = 218; bb = 224; } // hub centre cap
                    else {
                        var ang:Number = Math.atan2(dy, dx);
                        var per:Number = 1.25663706; // 2*pi / 5
                        var f:Number = ((ang % per) + per) % per - per * 0.5; // [-per/2, per/2], 0 = group axis
                        if (Math.abs(Math.abs(f) - 0.11) < 0.040) {
                            rr = 202; gg = 207; bb = 216; // 5 pairs of twin alloy spokes
                        }
                    }
                    bmp.fillRect(new Rectangle(x, y, 1, 1), 0xff000000 | (rr << 16) | (gg << 8) | bb);
                }
            }
            var tex:Texture = _clamped(bmp);
            _shTex.hubDisc = tex;
            return tex;
        }

        // See-through bicycle wheel (alpha-tested): black tyre band, silver rim,
        // 12 thin spokes and small hub, alpha=0 in the open spoke windows.
        public static function bikeWheel():Texture
        {
            if (_shTex.bikeWheel != null) return _shTex.bikeWheel as Texture;
            var S:int = 64;
            var bmp:BitmapData = new BitmapData(S, S, true, 0x00000000);
            for (var y:int = 0; y < S; y++) {
                for (var x:int = 0; x < S; x++) {
                    var dx:Number = (x + 0.5 - 32) / 31.0, dy:Number = (y + 0.5 - 32) / 31.0;
                    var r:Number = Math.sqrt(dx * dx + dy * dy);
                    if (r > 1.0) continue;
                    var a:int = 0, c:int = 0;
                    if (r > 0.87) { a = 255; c = 26; }
                    else if (r > 0.79) { a = 255; c = 205; }
                    else if (r < 0.09) { a = 255; c = 165; }
                    else {
                        var ang:Number = Math.atan2(dy, dx);
                        var distA:Number = Math.abs(Math.atan2(Math.sin(ang * 6.0), Math.cos(ang * 6.0)) / 6.0) * r;
                        if (distA < 0.020) { a = 255; c = 178; }
                    }
                    if (a > 0) bmp.fillRect(new Rectangle(x, y, 1, 1), (a << 24) | (c << 16) | (c << 8) | c);
                }
            }
            var tex:Texture = _clamped(bmp);
            _shTex.bikeWheel = tex;
            return tex;
        }

        // Soft contact shadow under vehicles / pedestrians (black RGB, radial alpha).
        public static function softShadow():Texture
        {
            if (_shTex.softShadow != null) return _shTex.softShadow as Texture;
            var S:int = 64;
            var bmp:BitmapData = new BitmapData(S, S, true, 0x00000000);
            for (var y:int = 0; y < S; y++) {
                for (var x:int = 0; x < S; x++) {
                    var dx:Number = (x + 0.5) / 32.0 - 1.0, dy:Number = (y + 0.5) / 32.0 - 1.0;
                    var r:Number = Math.sqrt(dx * dx + dy * dy);
                    if (r >= 1.0) continue;
                    var f:Number = 1.0 - r;
                    var a:int = int(Math.min(1.0, f * f * 2.4) * 165);
                    bmp.fillRect(new Rectangle(x, y, 1, 1), (a << 24));
                }
            }
            var tex:Texture = _spriteTex(bmp);
            _shTex.softShadow = tex;
            return tex;
        }

        // One centred line of text rasterised into a bitmap (the route Starling's
        // TrueTypeCompositor uses: BitmapData.draw(TextField)). `dy` shifts the
        // block down so the baseline lands where the canvas fillText put it.
        private static function _drawText(bmp:BitmapData, text:String, x:int, y:int,
                                          w:int, h:int, font:String, size:int,
                                          bold:Boolean, color:uint, dy:int):void
        {
            var tf:TextField = new TextField();
            tf.width = w;
            tf.height = h;
            var fmt:TextFormat = new TextFormat(font, size, color, bold);
            fmt.align = "center";
            tf.defaultTextFormat = fmt;
            tf.text = text;
            bmp.draw(tf, new Matrix(1, 0, 0, 1, x, y + dy));
        }

        // BitmapData has no roundRect (that is Graphics-only in AIR), so the two
        // rounded bars of the hot-dog drawing are row spans computed from the
        // corner radius.
        private static function _roundRect(bmp:BitmapData, x:int, y:int, w:int, h:int,
                                           r:Number, color:uint):void
        {
            var row:int;
            for (row = 0; row < h; row++)
            {
                var yy:Number = row + 0.5;
                var d:Number = 0;
                if (yy < r) d = r - yy;
                else if (yy > h - r) d = yy - (h - r);
                var inset:int = 0;
                if (d > 0) inset = int(r - Math.sqrt(r * r - d * d) + 0.5);
                if (w - 2 * inset <= 0) continue;
                bmp.fillRect(new Rectangle(x + inset, y + row, w - 2 * inset, 1), color);
            }
        }

        private static function _sstep(e0:Number, e1:Number, x:Number):Number
        {
            var t:Number = (x - e0) / (e1 - e0);
            if (t < 0) t = 0;
            if (t > 1) t = 1;
            return t * t * (3 - 2 * t);
        }

        // One row of the stairwell gradient (canvas y 272 -> 752).
        private static function _stairRow(y:int):uint
        {
            var t:Number = (y + 1 - 272) / (752 - 272);
            if (t <= 0) return 0xff090d0c;
            if (t >= 1) return 0xff6b706c;
            if (t < 0.45) return 0xff000000 | mixColor(0x090d0c, 0x252b2a, t / 0.45);
            return 0xff000000 | mixColor(0x252b2a, 0x6b706c, (t - 0.45) / 0.55);
        }

        private static function tiled(bmp:BitmapData, wrap:int):Texture
        {
            var tex:Texture = new Texture(bmp);
            tex.wrapS = wrap;
            tex.wrapT = wrap;
            tex.magFilter = Texture.LinearFilter;
            // A mip chain is mandatory when the min filter is a mip variant: AIR
            // drops the whole draw otherwise (R30 in three-api-design.md).
            tex.minFilter = Texture.LinearMipmapLinearFilter;
            tex.generateMipmaps = true;
            tex.colorSpace = Texture.SRGBColorSpace;
            return tex;
        }
    }
}