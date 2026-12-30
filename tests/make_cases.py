"""Writes small SVGs covering features and quirks that break other previewers."""
import base64, gzip, io, pathlib
from PIL import Image

out = pathlib.Path(__file__).parent / "svgs"
out.mkdir(exist_ok=True)
NS = 'xmlns="http://www.w3.org/2000/svg"'
XL = 'xmlns:xlink="http://www.w3.org/1999/xlink"'
buf = io.BytesIO()
Image.radial_gradient("L").resize((32, 32)).convert("RGB").save(buf, "PNG")
PNG = "data:image/png;base64," + base64.b64encode(buf.getvalue()).decode()

cases = {
 "heroicon_stroke_width": f'<svg {NS} fill="none" viewBox="0 0 24 24" stroke-width="1.5" stroke="currentColor"><path stroke-linecap="round" stroke-linejoin="round" d="M4.5 12.75l6 6 9-13.5"/></svg>',
 "inkscape_ns_css": f'<svg {NS} xmlns:svg="http://www.w3.org/2000/svg" width="100" height="100"><style>.a{{fill:#c00}}.b{{fill:#06c}}</style><rect class="a" width="60" height="60"/><circle class="b" cx="65" cy="65" r="30"/></svg>',
 "svg_prefix": '<svg:svg xmlns:svg="http://www.w3.org/2000/svg" width="100" height="100"><svg:rect x="10" y="10" width="80" height="80" fill="green"/></svg:svg>',
 "illustrator_entity": '<?xml version="1.0"?><!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd" [<!ENTITY ns_svg "http://www.w3.org/2000/svg"><!ENTITY col "#ff8800">]><svg xmlns="&ns_svg;" width="100" height="100"><circle cx="50" cy="50" r="40" fill="&col;"/></svg>',
 "long_comment": "<!--" + "license " * 300 + f'--><svg {NS} viewBox="0 0 100 100"><rect width="70" height="50" fill="purple"/></svg>',
 "single_quotes": "<svg xmlns='http://www.w3.org/2000/svg' width='100' height='50'><rect width='100' height='50' fill='teal'/></svg>",
 "no_size": f'<svg {NS}><rect x="10" y="10" width="80" height="40" fill="brown"/></svg>',
 "mm_units": f'<svg {NS} width="210mm" height="297mm" viewBox="0 0 210 297"><rect x="20" y="20" width="170" height="257" fill="none" stroke="navy" stroke-width="8"/></svg>',
 "embedded_png": f'<svg {NS} {XL} width="100" height="100"><image xlink:href="{PNG}" width="100" height="100"/></svg>',
 "text": f'<svg {NS} width="200" height="100"><text x="10" y="60" font-family="Arial" font-size="40" fill="#222">Hello Svg</text></svg>',
 "text_arabic": f'<svg {NS} width="200" height="100"><text x="100" y="60" text-anchor="middle" font-family="Arial" font-size="40">مرحبا بكم</text></svg>',
 "text_path": f'<svg {NS} {XL} width="200" height="100"><path id="p" d="M10 80Q100 0 190 80" fill="none" stroke="#ccc"/><text font-family="Arial" font-size="20"><textPath xlink:href="#p">Text along a curve</textPath></text></svg>',
 "blur_shadow": f'<svg {NS} width="100" height="100"><filter id="f" x="-50%" y="-50%" width="200%" height="200%"><feDropShadow dx="4" dy="4" stdDeviation="4" flood-opacity=".6"/></filter><rect x="20" y="20" width="50" height="50" fill="#f55" filter="url(#f)"/></svg>',
 "mask_gradient": f'<svg {NS} width="100" height="100"><linearGradient id="g"><stop stop-color="#fff"/><stop offset="1" stop-color="#000"/></linearGradient><mask id="m"><rect width="100" height="100" fill="url(#g)"/></mask><rect width="100" height="100" fill="blue" mask="url(#m)"/></svg>',
 "clip_path": f'<svg {NS} width="100" height="100"><clipPath id="c"><circle cx="50" cy="50" r="40"/></clipPath><g clip-path="url(#c)"><rect width="50" height="100" fill="red"/><rect x="50" width="50" height="100" fill="gold"/></g></svg>',
 "pattern": f'<svg {NS} width="100" height="100"><pattern id="p" width="20" height="20" patternUnits="userSpaceOnUse"><circle cx="10" cy="10" r="6" fill="green"/></pattern><rect width="100" height="100" fill="url(#p)"/></svg>',
 "symbol_use": f'<svg {NS} {XL} width="100" height="100"><symbol id="s" viewBox="0 0 10 10"><path d="M5 0L10 10H0z"/></symbol><use xlink:href="#s" width="40" height="40"/><use href="#s" x="50" y="50" width="40" height="40" fill="red"/></svg>',
 "marker": f'<svg {NS} width="100" height="100"><marker id="a" viewBox="0 0 10 10" refX="5" refY="5" markerWidth="6" markerHeight="6" orient="auto"><path d="M0 0L10 5L0 10z"/></marker><path d="M10 80L70 20" stroke="#000" stroke-width="3" marker-end="url(#a)"/></svg>',
 "blend_mode": f'<svg {NS} width="100" height="100"><circle cx="40" cy="50" r="30" fill="#ff0"/><circle cx="60" cy="50" r="30" fill="#0ff" style="mix-blend-mode:multiply"/></svg>',
 "css_variables": f'<svg {NS} width="100" height="100"><style>:root{{--c:#e91e63}}</style><rect width="100" height="100" style="fill:var(--c)"/></svg>',
 "css_variables_scoped": f'<svg {NS} viewBox="0 0 100 100"><style>:root{{--bg:#123;--fg:var(--accent,#fc0)}}@media (prefers-color-scheme:dark){{:root{{--bg:#fff}}}}.d{{fill:var(--fg)}}</style><rect width="100" height="100" fill="var(--bg)"/><circle class="d" cx="50" cy="50" r="30"/></svg>',
 "wrong_image_label": f'<svg {NS} {XL} width="100" height="100"><image xlink:href="{PNG.replace("image/", "img/")}" width="100" height="100"/></svg>',
 "text_scripts": f'<svg {NS} width="300" height="200" font-size="30" font-family="Segoe UI"><text x="5" y="40">日本語 한국어 中文</text><text x="5" y="90">हिन्दी ไทย עברית</text><text x="5" y="140">Привет ★ ✓ →</text></svg>',
 "foreign_object": f'<svg {NS} width="200" height="100"><rect width="200" height="100" fill="#def"/><foreignObject x="10" y="10" width="180" height="80"><div xmlns="http://www.w3.org/1999/xhtml" style="font:20px Arial">HTML in SVG</div></foreignObject></svg>',
 "animated": f'<svg {NS} width="100" height="100"><rect width="30" height="100" fill="orange"><animate attributeName="width" values="30;100;30" dur="4s" repeatCount="indefinite"/></rect></svg>',
 "broken_truncated": f'<svg {NS} width="100" height="100"><rect width="50" height="50"/><path d="M0 0L',
 "undeclared_xlink": f'<svg {NS} width="100" height="100"><rect id="r" width="40" height="40" fill="red"/><use xlink:href="#r" x="50" y="50"/></svg>',
}
for name, text in cases.items():
    (out / f"{name}.svg").write_text(text, encoding="utf-8")
(out / "utf16.svg").write_bytes(('<?xml version="1.0" encoding="UTF-16"?>' + cases["single_quotes"]).encode("utf-16"))
(out / "latin1.svg").write_bytes(('<?xml version="1.0" encoding="ISO-8859-1"?>' + cases["text"].replace("Hello", "Héllö")).encode("latin-1"))
(out / "gzipped.svgz").write_bytes(gzip.compress(cases["clip_path"].encode()))
