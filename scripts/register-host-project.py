#!/usr/bin/env python3
"""Run on the host, in a checkout root, to suggest that project in Clone Repository."""
import json
import os
from pathlib import Path
import tempfile

root = Path.cwd()
git = root / ".git"
if (not git.is_dir() or git.is_symlink() or not (git / "HEAD").is_file()
        or any(p.owner() != Path.home().owner() for p in (root, git))):
    raise SystemExit("Run in an account-owned checkout with a .git directory.")
registry = Path.home() / ".pre" / "workspaces.json"
registry.parent.mkdir(mode=0o700, exist_ok=True)
if registry.parent.is_symlink() or registry.is_symlink():
    raise SystemExit("Refusing a linked registry.")
data = json.loads(registry.read_text()) if registry.exists() else {}
projects = [p for p in data.get("projects", []) if p.get("path") != str(root)]
info = git.stat()
projects.append({"path": str(root), "git": f"{info.st_dev}:{info.st_ino}"})
projects.sort(key=lambda p: p["path"])
with tempfile.NamedTemporaryFile(mode="w", dir=registry.parent, delete=False) as output:
    json.dump({"projects": projects}, output, indent=2)
os.chmod(output.name, 0o600)
os.replace(output.name, registry)
print(root)
