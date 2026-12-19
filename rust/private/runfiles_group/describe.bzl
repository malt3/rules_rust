"""Packaging-time description of rust_binary and rust_test runfiles."""

load("@bazel_skylib//lib:paths.bzl", "paths")
load("@rules_runfiles_group//runfiles_group:describe.bzl", "describe")
load("//rust/private:providers.bzl", "CrateInfo")

def _runtime_only(_ctx, dep):
    runfiles = dep[DefaultInfo].default_runfiles
    if runfiles and (runfiles.files or runfiles.symlinks or runfiles.root_symlinks or runfiles.empty_filenames):
        return describe.entry(name = dep.label, content = runfiles)
    return None

def _key(f):
    # Distinct rules can declare the same shareable action. Keep each File
    # in the description but give the output a single owner. Use the exec
    # path so different configurations with the same short_path still clash.
    return f if f.is_source else (f.path, f.is_directory, getattr(f, "is_symlink", False))

def _claim(items, label, owners, files, changed):
    added = []
    for f in items:
        key = _key(f)
        owner = owners.get(key)
        if owner == None:
            owners[key] = label
            files.setdefault(label, {})[f] = True
            added.append(f)
        elif f not in files[owner]:
            # The winning edge must now include a second File for the output.
            files[owner][f] = True
            changed[owner] = True
    return added

def _assign_links(ctx, linked, file_owners, outputs, changed):
    # A file, workspace link and root link can all name one destination.
    # Keep each declared component for completeness, but in the same group.
    prefix = ctx.workspace_name + "/"
    extra_keys = {_key(f): True for extra in outputs.values() for f in extra} if linked else {}
    owners = {}
    links = {}
    roots = {}
    for field, base, assigned in [("symlinks", prefix, links), ("root_symlinks", "", roots)]:
        for label, rf in linked.items():
            for link in getattr(rf, field).to_list():
                dest = paths.normalize(base + link.path)
                f = link.target_file
                key = _key(f)
                owner = file_owners.get(key) if dest == paths.normalize(prefix + f.short_path) else None
                if owner and key in extra_keys:
                    # Even on a single edge, a forwarded alias and an added
                    # data output can otherwise land in different groups.
                    changed[owner] = True
                owner = owners.setdefault((dest, key), owner or label)
                aliases = assigned.setdefault(owner, {})
                if label != owner:
                    changed[label] = True
                    if (link.path, f) not in aliases:
                        changed[owner] = True
                aliases[(link.path, f)] = link
    return links, roots

def _content(ctx, label, files, links, roots):
    if label not in links and label not in roots:
        return depset(files)
    return ctx.runfiles(
        files = files,
        symlinks = depset(links.get(label, {}).values()),
        root_symlinks = depset(roots.get(label, {}).values()),
    )

def _with_empty_files(ctx, info, deps):
    # RC3 needs merge-only synthetic names to be visible in one group.
    # Relabel described edges rather than rewrapping their DefaultInfo.
    # That keeps the original supplier accessible through nested merges
    # when Bazel masks a redundant child of a directory.
    rf = info.default_runfiles
    executable = info.files_to_run.executable
    parts = [dep.default_runfiles for dep in deps.values() if dep.default_runfiles]
    inherited = {f: True for f in depset(transitive = [part.files for part in parts]).to_list()}
    extra = [f for f in rf.files.to_list() if f != executable and f not in inherited]
    if extra:
        parts.append(ctx.runfiles(files = extra))

    runtime = ctx.runfiles().merge_all(parts)
    entries = []
    merges = []
    if sorted(runtime.empty_filenames.to_list()) == sorted(rf.empty_filenames.to_list()):
        name = "rust-runtime#" + str(ctx.label)
        if extra:
            entries.append(describe.entry(name = name, content = depset(extra)))

        # This mixed group must not inherit a single child's classification.
        merges = [
            describe.merge_from(
                edge,
                fallback = _runtime_only,
                into = name,
                kind = "",
                rank = 0,
                do_not_merge = False,
                merge_affinity = "",
                weight = None,
            )
            for edge in ctx.rule.attr._runfiles_group_attrs
        ]
        content = depset([executable])
    else:
        # Even the executable's name affects this supplier.
        content = rf
    entries.append(describe.entry(name = ctx.label, content = content, do_not_merge = True))
    return describe.node(add = entries, merge_from = merges, executable_group = ctx.label)

def _describe(target, ctx):
    # rustc_compile_action forwards default_runfiles on these edges.
    edges = ctx.rule.attr._runfiles_group_attrs
    deps = {}
    rust_executables = {}
    for edge in edges:
        value = getattr(ctx.rule.attr, edge)
        if value:
            for dep in [value] if edge == "crate" else value:
                deps[dep.label] = dep[DefaultInfo]
                if CrateInfo in dep and deps[dep.label].files_to_run.executable:
                    rust_executables[dep.label] = True

    info = target[DefaultInfo]
    suppliers = []

    # Two direct crates can inherit the same leaf runfiles. Give nested Rust
    # executables first claim so they can forward their child groups intact.
    # Break ties by label to keep ownership independent of attribute order.
    def _ownership_order(label):
        return (0 if label in rust_executables else 1, label)

    inherited = {}
    linked = {}
    files = {}
    changed = {}

    for label in sorted(deps, key = _ownership_order):
        rf = deps[label].default_runfiles
        if not rf:
            continue
        if rf.empty_filenames:
            suppliers.append(label)
        if rf.symlinks or rf.root_symlinks:
            linked[label] = rf
        if not rf.files:
            continue
        all_files = rf.files.to_list()
        if len(_claim(all_files, label, inherited, files, changed)) != len(all_files):
            changed[label] = True

    # Only data also contributes DefaultInfo.files. A described dependency
    # can already include those outputs in a differently named group.
    outputs = {}
    for label in sorted([dep.label for dep in ctx.rule.attr.data]):
        extra = _claim(deps[label].files.to_list(), label, inherited, files, changed)
        if extra:
            outputs[label] = extra

    # rustc also selects configuration-specific runtime files (e.g. native
    # shared libraries and coverage tools). Read its actual selection here.
    executable = info.files_to_run.executable
    _claim([executable], ctx.label, inherited, files, changed)
    _claim(info.default_runfiles.files.to_list(), ctx.label, inherited, files, changed)
    links, roots = _assign_links(ctx, linked, inherited, outputs, changed)

    # A diamond can bring the same supplier through multiple edges. Only
    # forwarded edges retain it, since replacements rebuild files and links.
    # Keep one intact supplier if it accounts for every synthetic file.
    if suppliers or info.default_runfiles.empty_filenames:
        intact = [label for label in suppliers if label not in changed]
        if len(intact) != 1:
            return _with_empty_files(ctx, info, deps)
        supplied = deps[intact[0]].default_runfiles.empty_filenames
        if sorted(supplied.to_list()) != sorted(info.default_runfiles.empty_filenames.to_list()):
            return _with_empty_files(ctx, info, deps)

    entries = []
    for label, extra in outputs.items():
        if label not in changed:
            # Extra outputs (e.g. Kotlin .jdeps) must not enlarge the
            # executable group that the dependency forwards under its label.
            tool = deps[label].files_to_run.executable
            name = "rust-data#" + str(label) if tool in files[label] and tool not in extra else label
            entries.append(describe.entry(name = name, content = depset(extra)))

    # Preserve original groups and metadata unless an edge overlaps.
    replacements = {}
    for label in changed:
        if label == ctx.label:
            continue
        own_files = files.get(label, {}).keys()
        if not own_files and label not in links and label not in roots:
            replacements[label] = None
            continue
        replacements[label] = describe.entry(
            name = label,
            content = _content(ctx, label, own_files, links, roots),
            do_not_merge = deps[label].files_to_run.executable in own_files,
        )

    entries.append(describe.entry(
        name = ctx.label,
        content = _content(ctx, ctx.label, files[ctx.label].keys(), links, roots),
        do_not_merge = True,
    ))

    def _fallback(ctx, dep):
        return replacements[dep.label] if dep.label in replacements else _runtime_only(ctx, dep)

    def _on_described(_ctx, dep):
        return replacements.get(dep.label, "forward")

    merges = [describe.merge_from(edge, fallback = _fallback, on_described = _on_described) for edge in edges]
    return describe.node(add = entries, merge_from = merges, executable_group = ctx.label)

rust_runfiles_describer = describe.make_describer_rule(describe = _describe)
