#!/usr/bin/env python3
"""Register an app source file in Sectr.xcodeproj, in both targets (Sectr and Sectr App Store).

    add_to_xcodeproj.py SectrApp/Views/Foo/Bar.swift [--dry-run]

The project uses readable hand-made IDs:
  AA00000{1,2}00000000000000NN  build files (target 1 = Sectr, 2 = Sectr App Store)
  BB000001000000000000000NN     file references
  EE000001000000000000000N      groups
This picks the next free number of each kind, adds the file to the group for its folder (creating
that group under its parent folder's group if needed) and to both Sources build phases.
The file must live under SectrApp/; SectrCore sources are picked up by SwiftPM and need nothing here.
"""
import os
import re
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..", ".."))
PBXPROJ = os.path.join(ROOT, "Sectr.xcodeproj", "project.pbxproj")


def next_id(text, prefix, width):
    nums = [int(m, 16) for m in re.findall(prefix + r"([0-9A-F]{%d})\b" % width, text)]
    return (max(nums) + 1) if nums else 1


def fmt(prefix, n, width):
    return prefix + format(n, "0%dX" % width)


def find_group(text, folder):
    """The id of the PBXGroup whose `path = folder;` (exactly one expected), or None."""
    ids = re.findall(r"\t\t(EE[0-9A-F]{22}) /\* [^*]+ \*/ = \{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = \([^)]*\);\n\t\t\tpath = \"?%s\"?;" % re.escape(folder), text)
    if len(ids) > 1:
        sys.exit(f"More than one group has path = {folder}; add the file by hand.")
    return ids[0] if ids else None


def add_child(text, group_id, child_line):
    m = re.search(r"(\t\t%s /\* [^*]+ \*/ = \{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = \(\n)" % group_id, text)
    if not m:
        sys.exit(f"Group {group_id} not found.")
    end = text.index("\t\t\t);", m.end())
    return text[:end] + child_line + text[end:]


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    dry = "--dry-run" in sys.argv
    if len(args) != 1:
        sys.exit(__doc__)
    rel = args[0]
    if not rel.startswith("SectrApp/"):
        sys.exit("Only files under SectrApp/ go in the Xcode project.")
    name = os.path.basename(rel)
    folders = os.path.dirname(rel).split("/")[1:]          # below SectrApp/
    text = open(PBXPROJ).read()
    if f"/* {name} */ = {{isa = PBXFileReference" in text:
        sys.exit(f"{name} is already in the project.")

    file_n = next_id(text, "BB000001", 16)
    build_n = max(next_id(text, "AA000001", 16), next_id(text, "AA000002", 16))
    group_n = next_id(text, "EE000001", 16)
    file_id = fmt("BB000001", file_n, 16)

    # The group for the file's folder, creating missing groups from the top down.
    parent = find_group(text, "SectrApp")
    if parent is None:
        sys.exit("No group with path = SectrApp.")
    for folder in folders:
        gid = find_group(text, folder)
        if gid is None:
            gid = fmt("EE000001", group_n, 16)
            group_n += 1
            block = (f"\t\t{gid} /* {folder} */ = {{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n\t\t\t);\n"
                     f"\t\t\tpath = {folder};\n\t\t\tsourceTree = \"<group>\";\n\t\t}};\n")
            anchor = text.index("/* Begin PBXGroup section */\n") + len("/* Begin PBXGroup section */\n")
            text = text[:anchor] + block + text[anchor:]
            text = add_child(text, parent, f"\t\t\t\t{gid} /* {folder} */,\n")
        parent = gid

    # File reference and group membership.
    ref = (f"\t\t{file_id} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; "
           f"path = {name}; sourceTree = \"<group>\"; }};\n")
    anchor = text.index("/* Begin PBXFileReference section */\n") + len("/* Begin PBXFileReference section */\n")
    text = text[:anchor] + ref + text[anchor:]
    text = add_child(text, parent, f"\t\t\t\t{file_id} /* {name} */,\n")

    # Build files and both Sources phases.
    phases = [m.start() for m in re.finditer(r"isa = PBXSourcesBuildPhase;", text)]
    if len(phases) != 2:
        sys.exit(f"Expected 2 Sources build phases, found {len(phases)}.")
    for target in ("1", "2"):
        build_id = fmt(f"AA00000{target}", build_n, 16)
        line = (f"\t\t{build_id} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {file_id} /* {name} */; }};\n")
        anchor = text.index("/* Begin PBXBuildFile section */\n") + len("/* Begin PBXBuildFile section */\n")
        text = text[:anchor] + line + text[anchor:]
        # The phase that already lists this target's build files.
        for m in re.finditer(r"isa = PBXSourcesBuildPhase;\n\t\t\tbuildActionMask = \d+;\n\t\t\tfiles = \(\n", text):
            end = text.index("\t\t\t);", m.end())
            if f"AA00000{target}" in text[m.end():end]:
                text = text[:end] + f"\t\t\t\t{build_id} /* {name} in Sources */,\n" + text[end:]
                break
        else:
            sys.exit(f"No Sources phase for target {target}.")

    if dry:
        print(f"Would add {rel}: file {file_id}, build {fmt('AA000001', build_n, 16)} / {fmt('AA000002', build_n, 16)}")
        return
    open(PBXPROJ, "w").write(text)
    print(f"Added {rel} to both targets (file {file_id}).")


if __name__ == "__main__":
    main()
