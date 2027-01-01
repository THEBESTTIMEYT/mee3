#!/usr/bin/env python3
"""
Generates standalone PNG app icons (no Assets.car) for iOS 9.3.5:
  - AppIcon60x60@2x.png   (120x120)
  - AppIcon76x76@2x.png   (152x152)
  - AppIcon83.5x83.5@2x.png (167x167)

Uses the bundled user-supplied Messenger icon on macOS via `sips` (exact Lanczos resize + PNG),
with a zero-dependency pure-Python PNG fallback on Linux test environments.
"""
import base64
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib

USER_ICON_JPEG_B64 = (
    "/9j/4AAQSkZJRgABAQAAAQABAAD/2wCEAAkGBwgHBgkIBwgKCgkLDRYPDQwMDRsUFRAWIB0iIiAdHx8kKDQsJCYxJx8fLT0t"
    "MTU3Ojo6Iys/RD84QzQ5OjcBCgoKDQwNGg8PGjclHyU3Nzc3Nzc3Nzc3Nzc3Nzc3Nzc3Nzc3Nzc3Nzc3Nzc3Nzc3Nzc3Nzc3"
    "Nzc3Nzc3Nzc3N//AABEIAb8BvwMBEQACEQEDEQH/xAAbAAEBAAIDAQAAAAAAAAAAAAAAAQIHBAUGA//EAEUQAQABAwICBQcJ"
    "BQcDBQAAAAABAgMEBREGMRIhQVFhBxMicYGx0RQjMkJScpGhwRUzQ2LhU4KTorLC8CQl4iY0REVz/8QAGwEBAAMBAQEBAAAA"
    "AAAAAAAAAAECAwYEBQf/xAA4EQEBAAICAAQDBwIFBAIDAQAAAQIRAwQFEiExE0FRIjJhcYGh0ZGxFCNC4fAGM0PBNFJTYvEV"
    "/9oADAMBAAIRAxEAPwDeIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAG4JMxHOYBx7+oYVj9/mY9v792mPeNcODlz+7jb+lcSviHRqJ2nVMSZ/luxPuG88P7d/8AHf6V8p4n0WP/ALG1"
    "Pq3+CNxf/wDzO5/+OrHEujTy1G17d/gjzRF8M7k/8dfWjXdIr5alie29Ee880Z3odqe/Hf6OZazMa9G9nIs3I/kriU7jHLi5"
    "MfvY2fo++8JZm4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAJM7ATVERMzO0R2yEm/SOkz+KtHw96Zy6btcfVs+n"
    "7upaY19Dh8K7XN/p1Px9Hnc3j+5MzGBg0x3V36t/8sfFbyPrcX/T09+XP+n83+HS5XFmt5O++X5qJ7LNEU/1PK+jx+EdTD/T"
    "v866u/m5eR/7jKvXPvXJk09uHBxYfcxk/Rx+jHPaN/Urpr6qjyixKLiaWKlLgjTKKlLiixlG2+/apcVdVy7Go5tifmcu9R6r"
    "k7K+sYZ9biz+9jL+jtcTivV7G3Sv0Xojsu0b/nHWTkznzeHk8J6uf+nX5V3OFxzTO0ZuHtPbVaq3j8JXnY+sfP5fAr/4s/6u"
    "/wAHiDS83aLWVRTXP1Lnoz+bXHkwy9q+XzdDscX3sXabwu8agAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAASDjZmdjYNmb"
    "uXeotW4+tVVtv6kyW+zTi4eTly8vHN14/VuPaYqqt6VjdPsi9e6o9lPx2bTi+r73W8Bt+1z5a/Cfy8lqOq5+pzPy3KruUz9T"
    "fan8F5hJ7PvdfqcHX/7eOr+/9XCTp6BGkiNAjSRGgRoFdAjQK2CxKtxRplFSlxRpnFTO4q6ZRUzuKtjKJiefJncFdOz0/W9Q"
    "wJj5Pk1dCP4dfpU/gTPLH2ePn6PBz/fx/X5vVaXxpj3Zi3n2vMVf2lM70/GG+HZl+8+H2PBuTD14rv8Au9NYyLWRbpuWK6bl"
    "urlVTO8S9Ess3Hx88MsMvLlNV9kqgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAPndu0WaKrl2umiinrmqqdoiDV9k445ZXUnq"
    "8br3HNFuarGkUxcqjqm/XHox6o7Xow4LfXJ9/p+CXOebnuvw/l4fMy8jNyJv5d+u9d+1VPL1eD0TGSajo+Hi4+HHycc1Hx3T"
    "5WnoI8qdqjQI0CNAjSRGgRoEaSK6BGgV0Ctgbq3FDKKmdxRY+kVM7irplTUzuKtjOJZ5Yq2OZp2o5WnXfOYd6q3M9cx2VeuF"
    "JcsLuPPz9bj58fLyTb2mjcXWcvo2s+Kce7yivf0Kvg9XH2JfTL0rne34TycX2uL1n7z+XpqaulG8TvEvS+OyAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAAAAB1Wu63h6NYm5k1zNcx6FqifSqn/na04+LLO+j1dXp8vay8uE9Pq1nrnEGZrVz5+roWInemzTPox6++"
    "Xv4+HHCOt6nR4erPs+uX1/57Or3aae3ZujRs3NJ2I8ptTRsV0nYjSdiNGxGkqroEaSK2AjSRWwEaBWwFdBE7KXFDOKmdxRYz"
    "ipncVbGcVMssFbGcSyuKmnd6HxFlaXNNud72L/ZzPXTH8s/otx8uXH7+z5vd8N4+x9qemX1/lsHTNQxtRxovY1yKqe2J50+E"
    "w92Oczm45bn6/JwZeXOOWsxAAAAAAAAAAAAAAAAAAAAAAAAAAAOQPNcVcU2NHo8xYiL2bVHVTv1W475+D0cHXvL632fS6Hh2"
    "XZvmy9MWssrKvZmTXkZVyq7duTvVVV/zl4PpzCYzUdZx4YcWMxwmo+SfKvsNGzc0bN0aTs3NGzdGjZujyp2sSjym13V8qdiP"
    "Kna7o0nYrpO1VsBGkitiRWwFdJFbAU0CtgsTMKXFGmcVM7irYzipjcVbGcVMrirY5mnZ+Rp+TTfxbk01RzjsqjumFZbhdx5u"
    "x1sOfDy5xsXQdbsavY9Ha3fpj07Uzy8Y8Ht4+Wck/FyXd6OfVy9fXH5V2+7V4lAAAAAAAAAAAAAAAAAAAAAAAAAB5XjDimjS"
    "rc4eH6WbXHPstR3z490f8n19brXk+1l7PqeH+H3nvnz+7P3/ANmsa667ldVdyuquuqd6qqp3mZ75l9aY6dTNYzU9kTpOzc0G"
    "6PKbNzygjyp2po2I8psNJ2bq2GzdHlTtd0eVKxKtxTtd1dJ2bq2J2u6NJXdS4p2K6SK2ArYkV0CtiRSwFLEMolnliWPpTUyu"
    "KljOmpjlirY5GLk3cW/Rfx65ouUTvTVHYz9ZdxjycWPJjccpuVsjh3XbWrWejV6GTRHzlHf4x4Pbxcvnmvm5DvdHLq5enrjf"
    "b+HcxO7V4FAAAAAAAAAAAAAAAAAAAAAAAB53i/iOnRMWLdqaasy9vFun7Mfal6ur17zZevtH0Oh072c95fdn/NNU3bly9dru"
    "3q6q7lczVVVVO8zPe+5MJjNR1WMmM8snpGCdJ2GkbDSdho2I0bDRsRpO1Ro2I0na7o0bN0aTtd0aTsVsTsV0naxKtidrujyr"
    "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"
    "6dE0uu7HXkXJ6Fmnvq7/AFRzerqde8/Jr5T3evp9f/Ecvl+U92n5qmuua66pqrqmaqqp5zM85dH5ZJqOrlk9IQpYvKsM7F5W"
    "W7KxaVWdi0ZRLOxZlDOxeVWVi0JUsWe08mNcxlalbnlNFur86mHLPZzv/UOP2OO/n/6e/YuYAAAAAAAAAAAAAAAaj8o0/wDq"
    "m94Wbcfk67wf/wCJPzr28F+w8y+o02CNgjaiNgbA2CNgbA2Cduz4b0e5req2sWjeLUT0r1f2aO32zyh5O72p1uK533+X5oyz"
    "8sbpx7FvHs0WbNMUW6KYpppjsiHE5ZXK3LL3rxX1u31QAAAAAAAAMZpiYmJ64nsBwadD0mnI+UU6bhxf3385Finpfjs3/wAT"
    "z3Hy+e6/Nr8bl1rzVz+jEMGSgAAwu3abVFVdyYpopjeqqeUQmS26iZLfSNNcUa1Xrmq3MiJmMeiZosUz2U789vHn+Dqup1f8"
    "Pxa+d93UdPgnX4/L877uoiW1j1solnYtKrOxpFhnYtKzhnYtshnYvKyiWVi8rJnYtKrOxZ7DyZz/ANyzvGzT/ql5+Z8Hx/8A"
    "7OH53+zYbzuVAAAAAAAAAAAAAAAak8o0bcU3fGzbn3/B1vg//wASfnXq4r9h5l9VfYI2CNgjYI2BsDYGwNrTE1VRTTG8zO0R"
    "3q26m07bf4L0KNG0mmL1MfK7/p3p7u6n2e/dx3iPb/xPL6fdnt/LDPLzV6F4FAAAAAAAAAAAAAAEmQeD8pGveatU6Ti17V3I"
    "6WRVHZT2U+33et9vwnp+a/Gz9p7fy+r4b1928uXy9mu33rH21Z2LxlEs7FosSysXlZM7FljkzsXjKGdi0WGVi8rKGdi0VlYu"
    "9l5M4/7jnT3WaY/zS83P7R8H/qC/5WE/G/2bCeZywAAAAAAAAAAAAAADVflOt9HiOzc+3iU/lVW6nwTLfXs+lv8AaN+O/ZeS"
    "fZW2IV2CNgjahsEbA2BsDb2Hk70L5bmftLJt72Mer5qJ5VXO/wBnvfE8X7nw8Pg4X1vv+Rcmz6eTmYzUAAHwzMvHw7NV/LvU"
    "WbVPOuuraIW4+PLky8uE3U626O1xrw/du+bpz+jM/WrtV00/jMbPdfCu3jPN5P7bW+Hk9DRcouUU1266aqao3iqJ3iXgssuq"
    "oyQAAAAAAAAOs4g1azoumXc29MT0Y2oo3+nVPKHo6vXy7HLOPFrwcN5c5jGk8nJvZmRcycq50712qaq6u+fg7XHjx48ZjhNS"
    "OmwxxwxmOPswRYvFZ2LRWdi8ZM7FoyhlYvFhnYsrKxeMmdi8WGVi8ZM7Fo9z5MLfp6ld8LVP+qf1ePsfKOe/6gy9OPH8/wD0"
    "948zmwAAAAAAAAAAAAAAGuvKrY2yNOyIjnTXbmfbEx+rofAs/TPH8r/dfG6eDdAttRXYI2CNgjYGwNgbcvStPvarqFnCx49O"
    "7VtM/ZjtmfDZh2OfHg47yZfI23XpuFZ07Cs4mNT0bVqnox498+uXEcvLly53PL3o5SgAm4On4h4iwtDsxORV079X7uxT9Kr4"
    "R4vV1enydm/Z9vqmRqnXNbztbyPO5dyOhH7u1T9Gj4z4us6vU4+tj5cJ+d+rWajrXrXld/w1xTmaHci3138Oedmqfo+NM9nq"
    "5Pnd3w7j7M83tl9f5RljMm09I1bD1bFjIwrsV0z9KnlVRPdMdkuV5+vycGfk5J6sLLHPYoAAAAAASrkDT3HWv/tjVJs49fSw"
    "8WZpt9Gequrtq/SHX+FdL/D8Xmyn2r+34Pu9Pg+Fhu+9eciX1NPdtkpYmVYZWLyrDOxbbKGdi8rLdlYvFiWdi0WGdi0ZQysX"
    "iwysXlXftZWLytkeTWz0NKybu37y/wBXqiIj4vB2b9rTl/Hs98+OP0n969e874YAAAAAAAAAAAAAADx/lNx/OaFavbbzZvxP"
    "smJh9fwXPy9i4/WJ21e6pGwRaCuwRsDYI2BsQbbS8n2hfs7T4zcmjbKyY3iJ50UdkeueblPFe38bk+HjfTH+7Sez1sPlJUEm"
    "dgeN4q41s4HTxNKqpvZUdVVznRb+MvsdHwrLl1nzemP7021tk37uVfrv5Nyu7drnequqd5l02HHjx4+XCaidvmutKCZUF5XK"
    "0zUcvS8qMnBvTbuRz7YqjumO1hz9fj58PJyTcW9LPVtLhfi7F1qmmzd6NjN267Uz1V/dnt9XNy3d8O5OtfNPXH6/yxyw09JH"
    "XD5yigAAAA8h5QuIP2Zp8YONXtl5VM9cfUo7Z9vKPb3PreEdP4/J8TL7uP717Opw+fLzX2jU+0RG0dUR2Otfa3tYSvKyiVbF"
    "tqpYtGW7OxaKysXlWGVi8rKJZ2LysoZWLxYllYtKyZ2LLHUzsXba4Jx/k/DeJHbXE3J9svk893yVxvivJ5+3n+Ho71k+eAAA"
    "AAAAAAAAAAAA6rifEnO4fz7FMTNdVmqqiP5o64/OHp6XJ8LsYZfiNKc+uO12+2dolW0EbBGwRsEbA29HwPoU6xqkXb9Mzh40"
    "9K5vH06uyn9Xy/FO38Di8uP3r/zbTCbrbkREcock2UHwy8qzh2K7+VdotWqI3qrrnaIWwwy5MpjhN0a04p40v6l0sTTOlZw5"
    "6qrnKu58IdL0fC8eLWfL65ftP92dz+jyMdXJ9lGxK0oJlBbYL7QWlWKppqiqmZiqJ3iYnaYlGpZqr7e84W46qo6GHrdW9PKj"
    "K7vvfF8DveE++fB/T+P4Uyw+cbBt3KLtFNduuK6Ko3iqmd4n2uessuqyZgAA4ep6hY0zCvZeVX0bVumZnvme6PGWnDxZc2cw"
    "w96thhcrqNJatqF/VdQvZuTPp3J+j2Ux2R7Hcdbgx4OOYY/J9rjxmGMxjhS9DaVBpKsC7KFbFmTKxeLEs7F4rKxaMoZ2Lxlu"
    "ysXisrFoyhnYvGVFFd2um3biZrrmKaYjvnqhll6eq3mmM81+TeGHYpxsa1Yp5W6KaI9kbPh27u3BcmdzzuV+b7oUAAAAAAAA"
    "AAAAAAASYiYmJ5SDR+vYX7P1nMxYjam3dno/dnrj8pdx1OX4vDjn9Ywyuq4D0qWgrsEbBGwRsiKqpimjrqnqiO9Fsnubbs4f"
    "0u1pGlWMS11zFPSuVfaqnnLh+12Muxy3O/o9uE1NO0edZ1Wv69haJj+cyq97lX0LNM+lX/TxerrdPl7OWsZ6fVXLOY+7VOva"
    "/m65f6eVV0bMT83Yon0aPjPi6rq9Lj62Osff6vPc7k6p7UbBMoLSgtKC8oLSgvKgvKC8rvuGuKc3Qq6bX7/DmfSsVT9Hxpns"
    "9XJ87ueHcfZm/bL6/wAouEybH0virR9RoiaMy3Zrnnbv1RRVH48/Y5zn8O7PDl647n1nqzuFjuJyLMUdOb1uKefS6UbPJ5Mt"
    "60rquk1bi7R9Ooqn5XRkXOy3YnpzPtjqh7ODw3s81+7qfj6NMOLLJrTiTiLM16/FV75rHon5uxTPVHjPfLpun0ePq46nrfnX"
    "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"
    "bUcqO69X/ql3fD/28fyjg+f/ALuX51xmjJEpYyCSlLFKzGUpSUpY9qVoyhDfGs4VerBRtisIbYqNYDWA1gNYDWHrGkc/TtE1"
    "PU5icPCv10T/ABJp6NH4z1PLzdvg4fv5RpLI9bpfk6rmYr1bL6Mf2WPzn11T+kPk8/jmv+zj+t/hPxfo9ppWi6dpVHRwcWi3"
    "O2017b1T65nrfF5u1zc93yZbZ3K33c/aGCqgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAkg0lrVubes59FUbdHJuR1/el2/Vyl"
    "4ML+E/s4TtyzsZz8b/dwtm+2CTySlhKUuRgYGXqN7zOFj3L1Xb0Y6o9c8oZc3Px8M82d034eDk5brCbey0jyd3Kujc1bIiin"
    "n5mz1z7av6Pi8/jU9uHH9b/D7XX8Hvvy39I9jh8P6VhW4osafj7ds1URVM+2XxuTt9jku8s6+vx9Xh45rHGOPncKaLm7+dwL"
    "VMz9a16E/k14/EOzx+2dV5Ol1+T3xefzfJph3OvCz71nr+jdoi5H6S9/H47yz7+Mv7PDyeD8d+5lY6fI8nGrW+uxkYt7u65p"
    "n3Pbh43wX70s/djfCuWe2Urr73BXEFn/AODFf/53KZejHxXqZf6tfnEf4Lnx+X9HFr4c1qj6Wl5W/hTv7m073Vv+uJnBzT/S"
    "+c6Lq0c9MzP8Cr4Lf4vr/wD3n9Ws48/nFjRNWnlpmZ/g1fA/xfX/APvP6tcePL6Ptb4a1y79DS8j+9TEe+WeXf62PvnGs48/"
    "o5ljgrX7u2+JTb+/cphjl4r1Z/q3+jWceTssfydalXtN/MxrMfyxVXMe73vNn43wz7uNrXHCu3wvJ1gW9pzMvIv1R2UxFumf"
    "fP5vFyeN81+5jJ+//P6NJHf4PDekYG04+BZ6cfXrjpT+MvBy93scv386l20Q8ooAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AJMTPIHheN+Gb9/Jq1LT7fnKqo+etRz3j60d77fhnfxwx+Dyen0r4Hivh+eeXxuL9Y8DXE01TTV1VRO0xPOHQy7m3OXGy6rs"
    "dL0HUtVmJxMerzc/xa/Rp/Ht9jzc/d4OD799fo9nX6XPz+uGPp9XtdH4BxMeabmpXpybkfw6Y6NEfrL4nY8Y5M/Timp+77vX"
    "8H48PXlu7+z1uNi2cW1FrHt0WrdPKminaHyc88s75sruvr4YY4TWM1H2VWAAAAASYA2kADZGhUgAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAAAACTETO4PlXjWLkxNy1brqjtqpiZWmWUmpVbhjbux9ejtyVWNgUAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAH/9k="
)


def write_png(path: str, width: int, height: int, rgba_bytes: bytes) -> None:
    def chunk(chunk_type: bytes, data: bytes) -> bytes:
        c = chunk_type + data
        return struct.pack(">I", len(data)) + c + struct.pack(">I", zlib.crc32(c) & 0xFFFFFFFF)

    raw_rows = bytearray()
    stride = width * 4
    for y in range(height):
        raw_rows.append(0)
        raw_rows.extend(rgba_bytes[y * stride : (y + 1) * stride])

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    png_data = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", zlib.compress(bytes(raw_rows), 9))
        + chunk(b"IEND", b"")
    )
    with open(path, "wb") as f:
        f.write(png_data)


def render_messenger_icon_fallback(size: int) -> bytes:
    buf = bytearray(size * size * 4)
    cx = size * 0.5
    cy = size * 0.49
    rx = size * 0.34
    ry = size * 0.31

    for y in range(size):
        ty_g = y / max(1, size - 1)
        for x in range(size):
            r, g, b = 255, 255, 255
            dx = (x - cx) / rx
            dy = (y - cy) / ry
            in_bubble = (dx * dx + dy * dy) <= 1.0

            tx = (x - (cx - size * 0.17)) / (size * 0.13)
            ty = (y - (cy + size * 0.22)) / (size * 0.15)
            in_tail = (ty >= 0.0) and (ty <= 1.0) and (tx >= -0.35 * (1.0 - ty)) and (tx <= 0.85 * (1.0 - ty))

            if in_bubble or in_tail:
                tx_g = x / max(1, size - 1)
                mix = min(1.0, max(0.0, 0.55 * (1.0 - ty_g) + 0.45 * tx_g))
                r = int(0 + 255 * mix)
                g = int(136 + (90 - 136) * mix)
                b = int(255 + (170 - 255) * mix)

                nx = (x - cx) / size
                ny = (y - cy) / size
                if abs(ny) < 0.09:
                    target_y = -0.38 * nx
                    if abs(ny - target_y) < 0.038 and abs(nx) < 0.17:
                        r, g, b = 255, 255, 255

            idx = (y * size + x) * 4
            buf[idx] = r
            buf[idx + 1] = g
            buf[idx + 2] = b
            buf[idx + 3] = 255

    return bytes(buf)


def generate_with_sips(dest: str, dim: int, src_jpg_path: str) -> bool:
    sips = shutil.which("sips")
    if not sips:
        return False
    res = subprocess.run(
        [sips, "-s", "format", "png", "-z", str(dim), str(dim), src_jpg_path, "--out", dest],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )
    return res.returncode == 0 and os.path.exists(dest)


def main() -> None:
    out_dir = sys.argv[1] if len(sys.argv) > 1 else "build/Messenger.app"
    os.makedirs(out_dir, exist_ok=True)
    targets = [
        ("AppIcon60x60@2x.png", 120),
        ("AppIcon76x76@2x.png", 152),
        ("AppIcon83.5x83.5@2x.png", 167),
    ]

    with tempfile.NamedTemporaryFile(suffix=".jpg", delete=False) as tmp:
        tmp.write(base64.b64decode(USER_ICON_JPEG_B64))
        tmp_jpg = tmp.name

    try:
        for filename, dim in targets:
            dest = os.path.join(out_dir, filename)
            if generate_with_sips(dest, dim, tmp_jpg):
                print(f"Generated {dest} ({dim}x{dim}) from user icon via sips")
            else:
                write_png(dest, dim, dim, render_messenger_icon_fallback(dim))
                print(f"Generated {dest} ({dim}x{dim}) via fallback renderer")
    finally:
        if os.path.exists(tmp_jpg):
            os.remove(tmp_jpg)


if __name__ == "__main__":
    main()
