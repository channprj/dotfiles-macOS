import json
import os
from pathlib import Path
import stat
import sys
from tempfile import NamedTemporaryFile


def apply_attribution(path):
    try:
        original = path.lstat()
    except FileNotFoundError:
        original = None

    if original is not None and not stat.S_ISREG(original.st_mode):
        raise ValueError("settings must be a regular file")
    settings = json.loads(path.read_text(encoding="utf-8")) if original else {}
    if not isinstance(settings, dict):
        raise ValueError("settings must be a JSON object")
    attribution = settings.setdefault("attribution", {})
    if attribution is False:
        return
    if not isinstance(attribution, dict):
        raise ValueError("attribution must be an object or false")
    if attribution.get("commit") == "" and attribution.get("sessionUrl") is False:
        return
    attribution.update(commit="", sessionUrl=False)

    path.parent.mkdir(mode=0o700, exist_ok=True)
    with NamedTemporaryFile(
        mode="w", encoding="utf-8", dir=path.parent, prefix=".settings-", delete=False
    ) as temporary:
        staged = Path(temporary.name)
        try:
            json.dump(settings, temporary, indent=2, ensure_ascii=False, allow_nan=False)
            temporary.write("\n")
            temporary.flush()
            if original is None:
                os.link(staged, path)
            else:
                staged.chmod(stat.S_IMODE(original.st_mode))
                current = path.lstat()
                # Reading the file can change atime, even when no one edited it.
                if (
                    not os.path.samestat(current, original)
                    or current.st_size != original.st_size
                    or current.st_mtime_ns != original.st_mtime_ns
                    or current.st_ctime_ns != original.st_ctime_ns
                ):
                    raise ValueError("settings changed during installation")
                staged.replace(path)
        finally:
            staged.unlink(missing_ok=True)


if __name__ == "__main__":
    settings_path = Path(sys.argv[1])
    try:
        apply_attribution(settings_path)
    except (OSError, ValueError) as error:
        sys.exit(f"error: could not configure Claude attribution in {settings_path}: {error}")
