"""Draws the README's charts from what `bench.py --json` wrote: uv run --with pyte bench/chart.py bench.json"""

import json
import sys
from html import escape
from pathlib import Path

from bench import percentile

OUT = Path(__file__).resolve().parent.parent / "docs/images"
SURFACE, INK, MUTED, WELD, LAZY = "#282828", "#ebdbb2", "#a89984", "#7dbfa8", "#6b625a"
WIDTH, LEFT, RIGHT, BAR, ROW = 960, 290, 210, 14, 50
CHARTS = {  # title, percentile, metrics
    "bench-speed": [
        ("Abrir", 0.5, {
            "start_colour": "Um arquivo, já com cores",
            "start_markdown": "Um Markdown, já formatado",
        }),
        ("Navegar em um repositório grande", 0.5, {
            "explorer": "Abrir a árvore",
            "files_filter": "Filtrar a busca de arquivos",
            "files_open": "Abrir a busca de arquivos",
        }),
        ("Git, com 500 arquivos mudados", 0.5, {
            "git_signs": "Marcas ao lado das linhas",
            "git_status": "Abrir o Neogit",
        }),
    ],
    "bench-typing": [
        ("Arquivo de 45 mil linhas: as teclas mais lentas (p95)", 0.95, {
            "large_key": "Digitar uma letra",
            "large_scroll": "Rolar meia página",
            "large_down": "Descer uma linha",
        }),
    ],
}


def text(x, y, value, fill=INK, size=15, extra=""):
    return f'<text x="{x:.0f}" y="{y:.0f}" fill="{fill}" font-size="{size}" {extra}>{escape(value)}</text>'


def number(value):
    return f"{value:.0f}" if value >= 20 else f"{value:.1f}".replace(".", ",")


def bar(y, width, fill):
    """Square at the baseline, round at the end that carries the value."""
    w = max(width, 4)
    return (f'<path d="M{LEFT} {y}h{w - 4:.1f}a4 4 0 0 1 4 4v{BAR - 8}a4 4 0 0 1 -4 4h-{w - 4:.1f}z" fill="{fill}"/>')


def chart(groups, data):
    marks, y = [], 40
    for x, fill, name in ((LEFT, WELD, "weld"), (LEFT + 90, LAZY, "LazyVim")):
        marks += [f'<rect x="{x}" y="{y - 11}" width="12" height="12" rx="3" fill="{fill}"/>', text(x + 20, y, name)]
    marks.append(text(WIDTH - 40, y, "tempo em ms, menor é melhor", MUTED, 13, 'text-anchor="end"'))
    y += 44
    for title, p, metrics in groups:
        values = {m: [percentile(data[s][m], p) for s in ("weld", "lazyvim")] for m in metrics}
        scale = (WIDTH - LEFT - RIGHT) / max(max(pair) for pair in values.values())  # each group has its own
        marks.append(text(40, y, title, INK, 17, 'font-weight="600"'))
        y += 22
        for metric, label in metrics.items():
            marks.append(text(40, y + BAR + 6, label, MUTED))
            for i, (value, fill) in enumerate(zip(values[metric], (WELD, LAZY))):
                top = y + i * (BAR + 2)
                marks += [bar(top, value * scale, fill),
                          text(LEFT + value * scale + 10, top + 12, f"{number(value)} ms", INK if i == 0 else MUTED, 13)]
            times = values[metric][1] / values[metric][0]
            marks.append(text(WIDTH - 40, y + BAR + 8, f"{number(times)}×", WELD, 20, 'text-anchor="end" font-weight="600"'))
            y += ROW
        y += 34
    height = y - 24
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {WIDTH} {height}" role="img" '
            f'font-family="system-ui, -apple-system, Segoe UI, sans-serif"><title>weld e LazyVim: {escape(", ".join(g[0] for g in groups))}</title>'
            f'<rect width="{WIDTH}" height="{height}" rx="24" fill="{SURFACE}"/>' + "".join(marks) + "</svg>\n")


results = json.loads(Path(sys.argv[1]).read_text())["pty"]
OUT.mkdir(parents=True, exist_ok=True)
for name, groups in CHARTS.items():
    (OUT / f"{name}.svg").write_text(chart(groups, results))
