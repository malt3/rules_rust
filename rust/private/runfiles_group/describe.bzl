"""Packaging-time description of rust_binary and rust_test runfiles."""

load("@rules_runfiles_group//runfiles_group:describe.bzl", "describe")

def _runtime_only(_ctx, dep):
    runfiles = dep[DefaultInfo].default_runfiles
    if runfiles and (runfiles.files or runfiles.symlinks or runfiles.root_symlinks or runfiles.empty_filenames):
        return describe.entry(name = dep.label, content = runfiles)
    return None

def _claim(items, seen):
    unique = []
    for item in items:
        if item not in seen:
            seen[item] = True
            unique.append(item)
    return unique

def _describe(target, ctx):
    # rustc_compile_action forwards default_runfiles on these edges.
    edges = ctx.rule.attr._runfiles_group_attrs
    deps = {}
    for edge in edges:
        value = getattr(ctx.rule.attr, edge)
        if value:
            for dep in [value] if edge == "crate" else value:
                deps[dep.label] = dep[DefaultInfo]

    # Two direct crates can inherit the same leaf runfiles. Assign each item to
    # its first owner in label order, independent of how the edges were listed.
    # Preserve original groups and metadata unless an edge overlaps.
    inherited = {}
    symlinks = {}
    root_symlinks = {}
    replacements = {}
    for label in sorted(deps):
        info = deps[label]
        rf = info.default_runfiles
        if not rf:
            continue
        files = rf.files.to_list()
        links = [(s.path, s.target_file) for s in rf.symlinks.to_list()]
        roots = [(s.path, s.target_file) for s in rf.root_symlinks.to_list()]
        own_files = _claim(files, inherited)
        own_links = _claim(links, symlinks)
        own_roots = _claim(roots, root_symlinks)
        if len(own_files) == len(files) and len(own_links) == len(links) and len(own_roots) == len(roots):
            continue
        if rf.empty_filenames:
            # Starlark cannot recreate a runfiles object's empty-file supplier.
            continue
        replacements[label] = describe.entry(
            name = label,
            content = ctx.runfiles(files = own_files, symlinks = dict(own_links), root_symlinks = dict(own_roots)),
            do_not_merge = info.files_to_run.executable != None,
        ) if own_files or own_links or own_roots else None

    # Only data also contributes DefaultInfo.files. A described dependency
    # can already include those outputs in a differently named group.
    entries = []
    for label in sorted([dep.label for dep in ctx.rule.attr.data]):
        extra = _claim(deps[label].files.to_list(), inherited)
        if extra:
            entries.append(describe.entry(name = label, content = depset(extra)))

    # rustc also selects configuration-specific runtime files (e.g. native
    # shared libraries and coverage tools). Read its actual selection here.
    info = target[DefaultInfo]
    executable = info.files_to_run.executable
    owned = [f for f in info.default_runfiles.files.to_list() if f not in inherited]
    entries.append(describe.entry(
        name = ctx.label,
        content = depset([executable] + owned),
        do_not_merge = True,
    ))

    def _fallback(ctx, dep):
        return replacements[dep.label] if dep.label in replacements else _runtime_only(ctx, dep)

    def _on_described(_ctx, dep):
        return replacements.get(dep.label, "forward")

    merges = [describe.merge_from(edge, fallback = _fallback, on_described = _on_described) for edge in edges]
    return describe.node(add = entries, merge_from = merges, executable_group = ctx.label)

rust_runfiles_describer = describe.make_describer_rule(describe = _describe)
