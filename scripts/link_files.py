#!/usr/bin/env python

import shutil
from datetime import datetime
from pathlib import Path
from typing import TypedDict

import tomllib

REPO_ROOT = Path(__file__).resolve().parent.parent
BACKUP_DIR = (
    Path.home() / ".dot_files_backups" / datetime.now().strftime("%Y%m%d_%H%M%S")
)


class Config(TypedDict):
    src: Path
    dst: Path


def _load_config(root: Path) -> list[Config]:
    conf = root / "links.toml"
    result: list[Config] = []
    if conf.exists():
        with open(conf, "rb") as file:
            res = tomllib.load(file)
            for k, v in res.get("links", {}).items():
                result.append(
                    Config(src=(root / k).resolve(), dst=Path(v).expanduser())
                )
    return result


def _verify_existence(path: Path) -> bool:
    return path.exists() and not path.is_symlink()


def _verify_symlink(path: Path) -> bool:
    return path.is_symlink() and path.exists()


def link_items() -> None:
    configs: list[Config] = _load_config(REPO_ROOT)

    for each in configs:
        src = each["src"]
        dst = each["dst"]

        if not _verify_existence(src):
            print(f"[skip] source missing: {src}")
            continue

        if _verify_symlink(dst) and dst.resolve() == src:
            print(f"[ok] {src} -> {dst}")
            continue

        if dst.is_symlink():
            dst.unlink()
        elif dst.exists():
            BACKUP_DIR.mkdir(parents=True, exist_ok=True)
            backup_dst = BACKUP_DIR / dst.name
            shutil.move(str(dst), str(backup_dst))
            print(f"[back] {dst} -> {backup_dst}")

        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.symlink_to(src)
        print(f"[link] {src} -> {dst}")


if __name__ == "__main__":
    link_items()
