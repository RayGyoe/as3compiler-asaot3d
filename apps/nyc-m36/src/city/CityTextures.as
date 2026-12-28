// CityTextures -- every pixel the city wears, drawn into BitmapData at start-up.
//
// The reference builds its facades in a TSL fragment shader (fract() of a
// world-space uv  driving window grids). This port has no TSL and cannot need
// one: the same information (a window every 3.5 m, a mullion, a lit-window
// pattern at night) is a small tiling bitmap, and the geometry already carries
// metre-scaled uv runs (see CityGeo.addWall). Two things come out of that split:
//
//   * the facade tile is 4 floors x 2 bays, so ONE texture serves an 8 m
//     walk-up and a 300 m tower at the same real-world window size;
//   * the night version is a SEPARATE emissive tile rather than a shader branch,
//     so "windows light up after dark" is one float (emissiveIntensity) per
//     material and the fragment program never changes.
//
// All textures are generated, never loaded: no PNGs in assets/, so the demo keeps
// working from a bare checkout and the pixel content stays reviewable here.
package city
{
    import flash.display.BitmapData;
    import flash.geom.Matrix;
    import flash.geom.Rectangle;
    import flash.text.TextField;
    import flash.text.TextFormat;

    import asaot.three.textures.Texture;

    public class CityTextures
    {
        // Facade tile geometry, in metres. A tile is TILE_BAYS windows wide and
        // TILE_FLOORS storeys tall; the wall uv walks it in periods so the window
        // stays 3.5 m everywhere.
        public static const FLOOR_HEIGHT:Number = 3.5;
        public static const BAY_WIDTH:Number = 3.5;

        public static const MASONRY:int = 0;
        public static const GLASS:int = 1;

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

        // Masonry facade: 2 bays x 4 floors per tile, punched windows with sills.
        // `night` draws the emissive companion: black walls, warm lit windows.
        //
        // 256x512 (was 128x256). One tile covers 7 m x 14 m, so 128 px was ~4.5
        // px/m: on a building 10 m away every window edge landed on a half texel
        // and the whole facade turned into a checkerboard. 256 doubles the texel
        // density for 4 extra 512 KB bitmaps -- the cheapest visual fix in the file.
        public static function facadeTile(kind:int, night:Boolean, tone:int = 0):BitmapData
        {
            var w:int = 256;
            var h:int = 512;
            var bmp:BitmapData = new BitmapData(w, h, false, 0x000000);
            var r:Function = rng(night ? 0x51af93 : 0x2f8c11);

            var bays:int = (kind == GLASS) ? 3 : 2;
            var floors:int = (kind == GLASS) ? 5 : 4;
            var cellW:Number = w / bays;
            var cellH:Number = h / floors;

            // Wall base. Night leaves everything black except the windows, so
            // emissiveIntensity is the only knob that changes at dusk.
            //
            // TONE (gap batch P0-C): the masonry tile used to be one pale stone
            // tile tinted per bucket, so a whole avenue read as the same beige
            // mass. The reference's streets are a mix of red brick, pale stone
            // and brown brick; the hue belongs in the TILE (with its own mortar),
            // and the bucket tint stays near white (see CityBuilder.BUCKET_COLORS).
            var wall:uint = 0xcfc8bc;
            if (kind != GLASS)
            {
                if (tone == 1) wall = 0xbfb29c;        // pale stone / limestone
                else if (tone == 2) wall = 0x9d8b76;   // brown brick
                else wall = 0xa9624f;                  // red brick
            }
            if (night) bmp.fillRect(new Rectangle(0, 0, w, h), 0x000000);
            else if (kind == GLASS) bmp.fillRect(new Rectangle(0, 0, w, h), 0x9aa7b0);
            else bmp.fillRect(new Rectangle(0, 0, w, h), wall);

            var i:int;
            var j:int;

            // Masonry: per-course tone jitter. Without this a 40 m wall is one flat
            // colour and the only visible detail is the window grid -- which is
            // exactly what made the first pass read as a checkerboard.
            if (!night && kind != GLASS)
            {
                // Courses of brick: a mortar line every 8 px (a tile is 14 m tall,
                // so 8 px is ~0.2 m -- a course), each course split into 16 px
                // blocks (two bricks, ~0.9 m) with a per-block tint and a 1 px
                // head joint; odd courses are staggered by 8 px. At a street
                // camera this reads as brick texture rather than as flat paint.
                var cy:int;
                var course:int = 0;
                for (cy = 0; cy < h; cy += 8)
                {
                    bmp.fillRect(new Rectangle(0, cy, w, 1), scaleColor(wall, 0.78));
                    var cx2:int;
                    var off2:int = (course & 1) * 8;
                    for (cx2 = -off2; cx2 < w; cx2 += 16)
                    {
                        var kb:Number = 0.90 + r() * 0.18;
                        var bx0:int = cx2 < 0 ? 0 : cx2;
                        var bw0:int = cx2 + 16 > w ? w - bx0 : 16;
                        if (bw0 <= 0) continue;
                        bmp.fillRect(new Rectangle(bx0, cy + 1, bw0, 7), scaleColor(wall, kb));
                        if (cx2 >= 0) bmp.fillRect(new Rectangle(cx2, cy + 1, 1, 7), scaleColor(wall, 0.86));
                    }
                    course++;
                }
            }

            // Floor slab band. Masonry: a slightly proud band under each floor line
            // with a shadow beneath it (reads as a string course). Glass: a
            // continuous spandrel, which is what reads as "curtain wall".
            if (!night)
            {
                for (j = 0; j < floors; j++)
                {
                    var bandY:int = int(j * cellH + cellH - 8);
                    if (kind == GLASS)
                    {
                        bmp.fillRect(new Rectangle(0, bandY, w, 5), 0x7f8d97);
                    }
                    else
                    {
                        bmp.fillRect(new Rectangle(0, bandY, w, 4), scaleColor(wall, 1.10));
                        bmp.fillRect(new Rectangle(0, bandY + 4, w, 2), scaleColor(wall, 0.74));
                    }
                }
            }

            for (j = 0; j < floors; j++)
            {
                for (i = 0; i < bays; i++)
                {
                    // Window opening inside the cell. Masonry openings are narrow:
                    // 0.24 of the bay made every window square, and a square window
                    // on a stone wall reads as a punched hole, not as a sash.
                    var padX:Number = (kind == GLASS) ? cellW * 0.10 : cellW * 0.30;
                    var padTop:Number = (kind == GLASS) ? cellH * 0.12 : cellH * 0.16;
                    var padBottom:Number = (kind == GLASS) ? cellH * 0.24 : cellH * 0.26;
                    var x0:int = int(i * cellW + padX);
                    var x1:int = int((i + 1) * cellW - padX);
                    var y0:int = int(j * cellH + padTop);
                    var y1:int = int((j + 1) * cellH - padBottom);
                    var ww:int = x1 - x0;
                    var wh:int = y1 - y0;
                    if (ww < 4 || wh < 4) continue;

                    if (night)
                    {
                        // 34% of the windows are lit; the palette is warm tungsten
                        // with a few cool fluorescent offices. Above ~40% an office
                        // tower stops reading as "night" and starts reading as a
                        // lightbox -- the reference sits near a third.
                        var roll:Number = r();
                        if (roll < 0.34)
                        {
                            var lit:uint = (roll < 0.27) ? 0xffd79a : (roll < 0.31 ? 0xffe9c4 : 0xc9ddf5);
                            // Slight per-window brightness jitter keeps a whole
                            // facade from reading as one flat rectangle.
                            var k:Number = 0.72 + r() * 0.28;
                            bmp.fillRect(new Rectangle(x0, y0, ww, wh), scaleColor(lit, k));
                            // Blinds: a lit window with a darker strip at the top is
                            // the single cheapest "somebody lives here" cue.
                            if (r() < 0.4)
                            {
                                var bh:int = int(wh * (0.15 + r() * 0.4));
                                bmp.fillRect(new Rectangle(x0, y0, ww, bh), scaleColor(lit, k * 0.35));
                            }
                        }
                    }
                    else if (kind == GLASS)
                    {
                        // There is no environment map in this build, so a window
                        // pane has no reflection to sample: the "reflected sky" is
                        // baked in as a vertical gradient per pane. Without it every
                        // window reads as a hole punched through the wall.
                        // 0x46606f was too dark to survive a shaded facade: a whole
                        // glass tower read as navy, because the pane occupies ~85% of
                        // its cell and the mullions disappear under minification. The
                        // pane now starts at 0x5d7c8e (a shade lighter than the sky it
                        // reflects) and the gradient tops out near white.
                        // P2: there is no room env probe in this build, so the
                        // reflection of the OPPOSITE block is baked in: ~1 pane in 3
                        // carries the silhouette of a neighbouring tower across its
                        // lower two thirds (a dark band that rises from the sill),
                        // which is what gives a curtain wall its vertical variety.
                        if (r() < 0.34)
                        {
                            bmp.fillRect(new Rectangle(x0, y0, ww, wh), 0x7f9eb0);
                            bmp.fillRect(new Rectangle(x0, y0, ww, int(wh * 0.16)), 0xc4d9e6);
                            bmp.fillRect(new Rectangle(x0, y0 + int(wh * 0.30), ww, int(wh * 0.70)), 0x44586a);
                            bmp.fillRect(new Rectangle(x0, y0 + int(wh * 0.30), ww, int(wh * 0.12)), 0x566d81);
                            bmp.fillRect(new Rectangle(x0, y0 + int(wh * 0.62), ww, 2), 0x6c8496);
                        }
                        else
                        {
                            bmp.fillRect(new Rectangle(x0, y0, ww, wh), 0x7695a6);
                            bmp.fillRect(new Rectangle(x0, y0, ww, int(wh * 0.42)), 0xa3c2d6);
                            bmp.fillRect(new Rectangle(x0, y0, ww, int(wh * 0.15)), 0xd2e6f2);
                            // Inter-floor transom: a slim light band splits the pane and
                            // breaks a 5-storey run of identical glass.
                            bmp.fillRect(new Rectangle(x0, y0 + int(wh * 0.62), ww, 2), 0x9fb2bd);
                        }
                    }
                    else
                    {
                        // Reveal (the lit edges of the masonry around the opening),
                        // then the pane, then the sash.
                        bmp.fillRect(new Rectangle(x0 - 3, y0 - 3, ww + 6, wh + 6), 0xe8e2d5);
                        bmp.fillRect(new Rectangle(x0, y0, ww, wh), 0x2b3c4a);
                        bmp.fillRect(new Rectangle(x0, y0, ww, int(wh * 0.3)), 0x5f7f99);
                        // Double-hung sash: a horizontal meeting rail at 45% and a
                        // light frame around the pane. Two lines, and the window
                        // stops being a black rectangle.
                        var rail:uint = 0xd8d1c4;
                        bmp.fillRect(new Rectangle(x0, y0 + int(wh * 0.45), ww, 3), rail);
                        bmp.fillRect(new Rectangle(x0 + (ww >> 1) - 1, y0, 2, wh), rail);
                        bmp.fillRect(new Rectangle(x0, y0, ww, 2), rail);
                        bmp.fillRect(new Rectangle(x0, y1 - 2, ww, 2), rail);
                        // Sill: proud, lit on top, shadowed underneath.
                        bmp.fillRect(new Rectangle(x0 - 4, y1, ww + 8, 4), 0xd8d1c4);
                        bmp.fillRect(new Rectangle(x0 - 4, y1 + 4, ww + 8, 2), 0x9d9488);
                    }
                }
            }

            // Glass towers get a continuous mullion grid drawn over the whole tile.
            if (kind == GLASS && !night)
            {
                // 3 px at 256 wide is ~1.3 px at the old resolution: a mullion any
                // thinner collapses into the pane once the tile is minified on a
                // 300 m tower (the observed monotone navy facade).
                for (i = 0; i <= bays; i++)
                {
                    bmp.fillRect(new Rectangle(int(i * cellW) - 1, 0, 3, h), 0xa8b6c0);
                }
                for (j = 0; j <= floors; j++)
                {
                    bmp.fillRect(new Rectangle(0, int(j * cellH) - 1, w, 3), 0xa8b6c0);
                }
            }
            return bmp;
        }

        private static function scaleColor(hex:uint, k:Number):uint
        {
            var r:int = int(((hex >> 16) & 0xff) * k);
            var g:int = int(((hex >> 8) & 0xff) * k);
            var b:int = int((hex & 0xff) * k);
            return (r << 16) | (g << 8) | b;
        }

        public static function facade(kind:int, night:Boolean, tone:int = 0):Texture
        {
            var tex:Texture = new Texture(facadeTile(kind, night, tone));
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