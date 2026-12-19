"""Checks individual identity-packager group contents."""

load("@rules_runfiles_group//runfiles_group:describe.bzl", "describe")
load("@rules_runfiles_group//runfiles_group:identity_packager.bzl", "RunfilesGroupIdentityInfo", "runfiles_groups_identity_aspect")
load("@rules_runfiles_group//runfiles_group:packager.bzl", "packager")

def _membership(ctx):
    subject = ctx.attr.subject
    result = packager.finalize(ctx, subject[RunfilesGroupIdentityInfo], packager.IDENTITY_OPS, aspect_hints = [])
    actual = {g.name: packager.files(g.handle).to_list() for g in result.groups}
    expected = {
        subject.label: [subject[DefaultInfo].files_to_run.executable],
        ctx.attr.direct.label: [ctx.file.direct],
        ctx.attr.middle.label: [ctx.file.runtime],
        ctx.attr.sibling.label: [ctx.file.sibling_data],
    }
    if ctx.attr.nested:
        expected[ctx.attr.nested.label] = [ctx.attr.nested[DefaultInfo].files_to_run.executable]
    if ctx.attr.supplier:
        expected[ctx.attr.supplier.label] = ctx.attr.supplier[DefaultInfo].default_runfiles.files.to_list()
    if ctx.attr.tool:
        tool = ctx.attr.tool
        executable = tool[DefaultInfo].files_to_run.executable
        expected[tool.label] = [executable]
        expected["rust-data#" + str(tool.label)] = [f for f in tool[DefaultInfo].files.to_list() if f != executable]
    if actual != expected:
        return [AnalysisTestResultInfo(
            success = False,
            message = "expected groups %s, got %s" % (expected, actual),
        )]
    links = packager.runfiles(ctx, result.by_name[ctx.attr.middle.label].handle)
    aliases = {link.path: link.target_file for link in links.symlinks.to_list()}
    root_aliases = {link.path: link.target_file for link in links.root_symlinks.to_list()}
    ok = (
        aliases == {"named_runtime.txt": ctx.file.runtime, ctx.file.runtime.short_path: ctx.file.runtime} and
        root_aliases == {"root_runtime.txt": ctx.file.runtime, ctx.workspace_name + "/named_runtime.txt": ctx.file.runtime} and
        result.executable_group == subject.label and
        (not ctx.attr.nested or result.by_name[ctx.attr.nested.label].do_not_merge) and
        result.by_name[subject.label].do_not_merge
    )
    return [AnalysisTestResultInfo(success = ok, message = "expected protected executables and runtime aliases, got protected %s, aliases %s, root aliases %s" % ([g.name for g in result.groups if g.do_not_merge], aliases, root_aliases))]

membership_test = rule(
    implementation = _membership,
    analysis_test = True,
    attrs = {
        "subject": attr.label(aspects = [runfiles_groups_identity_aspect], mandatory = True),
        "direct": attr.label(default = ":direct.txt", allow_single_file = True),
        "runtime": attr.label(default = ":runtime.txt", allow_single_file = True),
        "middle": attr.label(default = ":middle"),
        "nested": attr.label(),
        "supplier": attr.label(),
        "tool": attr.label(),
        "sibling": attr.label(default = ":sibling"),
        "sibling_data": attr.label(default = ":sibling.txt", allow_single_file = True),
    },
)

def _linked_data(ctx):
    # Different dependencies can refer to the same runfiles destination as
    # both an ordinary file and a link, or as a workspace and a root link.
    if ctx.attr.same_destinations:
        return [DefaultInfo(files = depset(), runfiles = ctx.runfiles(
            symlinks = {ctx.file.src.short_path: ctx.file.src},
            root_symlinks = {ctx.workspace_name + "/named_runtime.txt": ctx.file.src},
        ))]
    return [DefaultInfo(files = depset(), runfiles = ctx.runfiles(
        symlinks = {"named_runtime.txt": ctx.file.src},
        root_symlinks = {"root_runtime.txt": ctx.file.src},
    ))]

linked_data = rule(
    implementation = _linked_data,
    attrs = {
        "src": attr.label(allow_single_file = True, mandatory = True),
        "same_destinations": attr.bool(),
    },
)

def _describe_data(target, ctx):
    # The output is already in a group named after the file, not the rule.
    return describe.node(add = [describe.entry(
        name = ctx.rule.attr.src.label,
        content = target[DefaultInfo].default_runfiles,
        kind = "debug",
        rank = -1,
        merge_affinity = "symbols",
    )])

data_describer = describe.make_describer_rule(describe = _describe_data)

def _described_data(ctx):
    if ctx.attr.link_only:
        runtime = ctx.runfiles(symlinks = {ctx.file.src.short_path: ctx.file.src})
    else:
        runtime = ctx.runfiles(files = [ctx.file.src])
    return [DefaultInfo(files = depset([ctx.file.src]), runfiles = runtime)]

described_data = rule(
    implementation = _described_data,
    attrs = {
        "src": attr.label(allow_single_file = True, mandatory = True),
        "link_only": attr.bool(),
        "_aspect_rule_hints": attr.label_list(default = [":data_describer"]),
    },
)

def _generated_data(ctx):
    f = ctx.actions.declare_file("shared.txt")
    ctx.actions.write(f, "shared")
    if ctx.attr.output_only:
        return [DefaultInfo(files = depset([f]), runfiles = ctx.runfiles())]
    return [DefaultInfo(files = depset(), runfiles = ctx.runfiles(
        files = [f],
        symlinks = {f.short_path: f},
        root_symlinks = {"shared_alias": f},
    ))]

generated_data = rule(
    implementation = _generated_data,
    attrs = {"output_only": attr.bool()},
)

def _tool_with_outputs(ctx):
    # Like a Kotlin binary, expose an auxiliary output outside the runfiles.
    executable = ctx.actions.declare_file(ctx.label.name)
    auxiliary = ctx.actions.declare_file(ctx.label.name + ".jdeps")
    ctx.actions.write(executable, "#!/bin/sh\nexit 0\n", is_executable = True)
    ctx.actions.write(auxiliary, "extra")
    return [DefaultInfo(
        executable = executable,
        files = depset([executable, auxiliary]),
        runfiles = ctx.runfiles(files = [executable]),
    )]

tool_with_outputs = rule(implementation = _tool_with_outputs, executable = True)

def _merged_initializer(ctx):
    subject = ctx.attr.subject
    plan = packager.plan(ctx, subject)
    outputs = {o.name: o for o in plan.outputs}
    for nested in ctx.attr.tools:
        name = packager.name_str(nested.label)
        if name not in outputs or not outputs[name].do_not_merge:
            return [AnalysisTestResultInfo(success = False, message = "lost protected group %s in %s" % (name, outputs.keys()))]

    # The python output alone can synthesize an initializer. Its sibling
    # supplies bytecode, so check the effective tree after merging the plan.
    merged = packager.runfiles(ctx, packager.union(ctx, [o.content for o in plan.outputs]))
    expected = subject[DefaultInfo].default_runfiles.empty_filenames.to_list()
    actual = merged.empty_filenames.to_list()
    initializer = ctx.file.bytecode.short_path.removesuffix("c")
    python = packager.runfiles(ctx, outputs["python"])
    ok = (
        ctx.file.bytecode in merged.files.to_list() and
        initializer in python.empty_filenames.to_list() and
        initializer not in actual and
        sorted(actual) == sorted(expected)
    )
    return [AnalysisTestResultInfo(success = ok, message = "expected separate bytecode and empty names %s, got %s" % (expected, actual))]

merged_initializer_test = rule(
    implementation = _merged_initializer,
    analysis_test = True,
    attrs = packager.with_policy({
        "subject": attr.label(aspects = [packager.aspect], mandatory = True),
        "tools": attr.label_list(default = [":one_supplier", ":app"]),
        "bytecode": attr.label(default = ":bytecode", allow_single_file = True),
    }),
)

def _projected_supplier(ctx):
    subject = ctx.attr.subject
    plan = packager.finalize(ctx, subject[RunfilesGroupIdentityInfo], packager.IDENTITY_OPS, aspect_hints = [])
    runtime = plan.by_name["rust-runtime#" + str(subject.label)]

    # The mixed runtime is not debug data just because one child is.
    if runtime.kind or runtime.rank or runtime.do_not_merge or runtime.merge_affinity or runtime.weight != None:
        return [AnalysisTestResultInfo(success = False, message = "mixed runtime inherited child metadata: %s" % runtime.kind)]
    child = ctx.file.child
    initializer = child.short_path.rpartition("/")[0] + "/__init__.py"

    # Recompute synthetic names after Bazel masks the redundant child.
    # A merged handle alone cannot remove a file from a native supplier.
    parts = [packager.runfiles(ctx, handle) for _, handle in runtime.pieces.to_list()]
    files = [f for part in parts for f in part.files.to_list()]
    visible = ctx.runfiles().merge_all([part for part in parts if child not in part.files.to_list()])
    ok = (
        initializer in packager.runfiles(ctx, runtime.handle).empty_filenames.to_list() and
        initializer not in visible.empty_filenames.to_list() and
        len(files) == len(depset(files).to_list()) and
        visible.empty_filenames and
        plan.by_name[subject.label].do_not_merge
    )
    return [AnalysisTestResultInfo(success = bool(ok), message = "expected an intact empty-file supplier independent of the projected child")]

projected_supplier_test = rule(
    implementation = _projected_supplier,
    analysis_test = True,
    attrs = {
        "subject": attr.label(aspects = [runfiles_groups_identity_aspect], mandatory = True),
        "child": attr.label(default = ":extra/data.py", allow_single_file = True),
    },
)
