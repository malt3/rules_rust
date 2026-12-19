"""Packaging-time description of rust_binary and rust_test runfiles."""

load("@bazel_skylib//lib:paths.bzl", "paths")
load("@rules_runfiles_group//runfiles_group:describe.bzl", "describe")
load("//rust/private:providers.bzl", "CrateInfo")

def _runtime_only(_ctx, dep):
    runfiles = dep[DefaultInfo].default_runfiles
    if runfiles and (runfiles.files or runfiles.symlinks or runfiles.root_symlinks or runfiles.empty_filenames):
        return describe.entry(name = dep.label, content = runfiles)
    return None

def _claim(files, label, owners):
    unique = []
    for f in files:
        if f not in owners:
            owners[f] = label
            unique.append(f)
    return unique

def _assign_links(ctx, linked, file_owners, changed):
    # A file, workspace link and root link can all name one destination.
    # Keep each declared component for completeness, but in the same group.
    prefix = ctx.workspace_name + "/"
    owners = {}
    links = {}
    roots = {}
    for field, base, assigned in [("symlinks", prefix, links), ("root_symlinks", "", roots)]:
        for label, rf in linked.items():
            for link in getattr(rf, field).to_list():
                dest = paths.normalize(base + link.path)
                f = link.target_file
                owner = file_owners.get(f) if dest == paths.normalize(prefix + f.short_path) else None
                owner = owners.setdefault((dest, f), owner or label)
                aliases = assigned.setdefault(owner, {})
                if label != owner:
                    changed[label] = True
                    if link.path not in aliases:
                        changed[owner] = True
                aliases[link.path] = f
    return links, roots

def _content(ctx, label, files, links, roots):
    if label not in links and label not in roots:
        return depset(files)
    return ctx.runfiles(files = files, symlinks = links.get(label, {}), root_symlinks = roots.get(label, {}))

def _with_empty_files(ctx, info, deps):
    # Bazel computes synthetic files (e.g. Python __init__.py) across the
    # merged tree. Keep the supplier and all its inputs together. Starlark
    # cannot construct just the missing empty files on individual edges.
    rf = info.default_runfiles
    executable = info.files_to_run.executable
    runtime = ctx.runfiles(files = [f for f in rf.files.to_list() if f != executable]).merge_all([
        dep.default_runfiles
        for dep in deps.values()
        if dep.default_runfiles
    ])
    entries = []
    if sorted(runtime.empty_filenames.to_list()) == sorted(rf.empty_filenames.to_list()):
        entries.append(describe.entry(name = "rust-runtime#" + str(ctx.label), content = runtime))
        content = depset([executable])
    else:
        # Even the executable's name affects this supplier.
        content = rf
    entries.append(describe.entry(name = ctx.label, content = content, do_not_merge = True))
    return describe.node(add = entries, merge_from = [], executable_group = ctx.label)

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
    if info.default_runfiles.empty_filenames:
        return _with_empty_files(ctx, info, deps)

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
            return _with_empty_files(ctx, info, deps)
        if rf.symlinks or rf.root_symlinks:
            linked[label] = rf
        if not rf.files:
            continue
        all_files = rf.files.to_list()
        files[label] = _claim(all_files, label, inherited)
        if len(files[label]) != len(all_files):
            changed[label] = True

    # Only data also contributes DefaultInfo.files. A described dependency
    # can already include those outputs in a differently named group.
    entries = []
    for label in sorted([dep.label for dep in ctx.rule.attr.data]):
        extra = _claim(deps[label].files.to_list(), label, inherited)
        if extra:
            entries.append(describe.entry(name = label, content = depset(extra)))

    # rustc also selects configuration-specific runtime files (e.g. native
    # shared libraries and coverage tools). Read its actual selection here.
    executable = info.files_to_run.executable
    inherited[executable] = ctx.label
    owned = [executable] + _claim(info.default_runfiles.files.to_list(), ctx.label, inherited)
    links, roots = _assign_links(ctx, linked, inherited, changed)

    # Preserve original groups and metadata unless an edge overlaps.
    replacements = {}
    for label in changed:
        if label == ctx.label:
            continue
        own_files = files.get(label, [])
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
        content = _content(ctx, ctx.label, owned, links, roots),
        do_not_merge = True,
    ))

    def _fallback(ctx, dep):
        return replacements[dep.label] if dep.label in replacements else _runtime_only(ctx, dep)

    def _on_described(_ctx, dep):
        return replacements.get(dep.label, "forward")

    merges = [describe.merge_from(edge, fallback = _fallback, on_described = _on_described) for edge in edges]
    return describe.node(add = entries, merge_from = merges, executable_group = ctx.label)

rust_runfiles_describer = describe.make_describer_rule(describe = _describe)
