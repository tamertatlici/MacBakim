#!/usr/bin/env python3
"""MacBakım çeviri üreticisi.

Kaynak koddaki tüm t("...") anahtarlarını ve ekranda çevrilen sabit değerleri toplar,
tools/translations.py ile karşılaştırır (eksik çeviri varsa hata verir) ve src/I18n.swift dosyasını üretir.
Kullanım:  python3 tools/gen_i18n.py
"""
import glob, os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "src")
sys.path.insert(0, os.path.join(ROOT, "tools"))
from translations import T  # noqa: E402

LIT = r'"((?:[^"\\]|\\.)*)"'

def unescape(s):
    return s.replace('\\"', '"').replace("\\\\", "\\")

def keys_in_source():
    keys = []
    def add(k):
        k = unescape(k)
        if k not in keys:
            keys.append(k)
    for f in sorted(glob.glob(os.path.join(SRC, "*.swift"))):
        name = os.path.basename(f)
        if name == "I18n.swift":
            continue
        s = open(f, encoding="utf-8").read()
        for m in re.finditer(r'\bt\(\s*' + LIT, s):
            add(m.group(1))
        if name in ("Monitor.swift", "AppUpdates.swift"):
            for m in re.finditer(r'case \w+ = ' + LIT, s):
                add(m.group(1))
        if name == "AppUpdates.swift":
            for line in s.splitlines():
                if "a.note =" in line:
                    for m in re.finditer(LIT, line):
                        add(m.group(1))
        if name == "Tools.swift":
            blk = s[s.index("static let known"):s.index("static func describe")]
            for m in re.finditer(r'\(' + LIT + r',\s*' + LIT + r'\)', blk):
                add(m.group(2))
            for k in ["Kullanıcı", "Sistem", "Sistem servisi", "macOS güncel", "Kontrol edilemedi", "Üçüncü taraf arka plan servisi."]:
                add(k)
    return keys

def swift(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'

def main():
    keys = keys_in_source()
    missing = [k for k in keys if k not in T]
    unused = [k for k in T if k not in keys]
    if missing:
        print("EKSİK ÇEVİRİ (%d):" % len(missing))
        for k in missing:
            print("  " + k)
        sys.exit(1)
    for k in unused:
        print("kullanılmayan çeviri: " + k)
    bad = [k for k in keys for i in range(10) if ("{%d}" % i) in k and not all(("{%d}" % i) in v for v in T[k])]
    if bad:
        print("YER TUTUCU UYUŞMAZLIĞI:", bad)
        sys.exit(1)
    lines = [
        "// Bu dosya tools/gen_i18n.py tarafından üretilir. Elle değiştirmeyin; çevirileri tools/translations.py içinde düzenleyin.",
        "import Foundation",
        "",
        "enum Lang: String, CaseIterable, Identifiable {",
        "    case tr, en, ar",
        "    var id: String { rawValue }",
        "    var title: String {",
        "        switch self {",
        '        case .tr: return "Türkçe"',
        '        case .en: return "English"',
        '        case .ar: return "العربية"',
        "        }",
        "    }",
        "    var isRTL: Bool { self == .ar }",
        "    var locale: Locale { Locale(identifier: rawValue) }",
        "    static var current: Lang = .tr",
        "}",
        "",
        "/// Türkçe metni seçili dile çevirir; {0}, {1}... yer tutucularını sırayla doldurur.",
        "func t(_ s: String, _ args: CustomStringConvertible...) -> String {",
        "    var out = s",
        "    if Lang.current != .tr, let pair = I18n.table[s] {",
        "        out = Lang.current == .en ? pair.0 : pair.1",
        "    }",
        "    for (i, a) in args.enumerated() { out = out.replacingOccurrences(of: \"{\\(i)}\", with: a.description) }",
        "    return out",
        "}",
        "",
        "enum I18n {",
        "    static let table: [String: (String, String)] = [",
    ]
    for k in keys:
        en, ar = T[k]
        lines.append("        %s: (%s, %s)," % (swift(k), swift(en), swift(ar)))
    lines += ["    ]", "}", ""]
    out = os.path.join(SRC, "I18n.swift")
    open(out, "w", encoding="utf-8").write("\n".join(lines))
    print("I18n.swift üretildi: %d anahtar" % len(keys))

if __name__ == "__main__":
    main()
