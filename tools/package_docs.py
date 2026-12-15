"""Stage package manuals and check relative links in the extracted archive."""
import argparse
from pathlib import Path
import re
import shutil
from urllib.parse import quote, unquote, urlsplit

# The project manuals use inline Markdown links with unquoted paths.
LINK = re.compile(r"(?<=\]\()([^\s)]+)(?=\))")
REPOSITORY = "https://github.com/Aneesh495/click-craft"


def manuals(root):
    yield root / "README.md"
    yield from sorted((root / "docs").rglob("*.md"))
    if (root / "WINDOWS.md").is_file():
        yield root / "WINDOWS.md"


def local_target(document, destination):
    url = urlsplit(destination)
    if url.scheme or url.netloc or not url.path:
        return None
    return (document.parent / unquote(url.path)).resolve()


def check(root):
    failures = []
    for document in manuals(root):
        for match in LINK.finditer(document.read_text(encoding="utf-8")):
            target = local_target(document, match[0])
            if target is not None and (not target.is_relative_to(root) or not target.exists()):
                failures.append(f"{document.relative_to(root)}: {match[0]}")
    if failures:
        raise SystemExit("Missing packaged documentation targets:\n" + "\n".join(failures))


def stage(project, root, source):
    if not re.fullmatch(r"[0-9a-f]{40}", source):
        raise SystemExit("Expected an exact source commit")
    shutil.copy2(project / "README.md", root)
    shutil.copytree(project / "docs", root / "docs")
    for document in manuals(root):
        source_document = project / document.relative_to(root)

        def link(match):
            destination = match[0]
            packaged = local_target(document, destination)
            if packaged is None or (packaged.is_relative_to(root) and packaged.exists()):
                return destination
            original = local_target(source_document, destination)
            if not original.is_relative_to(project) or not original.exists():
                return destination  # check() will report the genuine broken link.
            url = urlsplit(destination)
            kind = "tree" if original.is_dir() else "blob"
            return (f"{REPOSITORY}/{kind}/{source}/{quote(original.relative_to(project).as_posix())}"
                    + ("?" + url.query if url.query else "")
                    + ("#" + url.fragment if url.fragment else ""))

        content = document.read_text(encoding="utf-8")
        document.write_text(LINK.sub(link, content), encoding="utf-8")
    check(root)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive_root", type=Path)
    parser.add_argument("--project", type=Path)
    parser.add_argument("--source")
    args = parser.parse_args()
    if (args.project is None) != (args.source is None):
        parser.error("--project and --source must be supplied together")
    root = args.archive_root.resolve()
    if args.project is None:
        check(root)
    else:
        stage(args.project.resolve(), root, args.source)
