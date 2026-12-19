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
    return describe.node(add = [describe.entry(name = ctx.rule.attr.src.label, content = target[DefaultInfo].default_runfiles)])

data_describer = describe.make_describer_rule(describe = _describe_data)

def _described_data(ctx):
    return [DefaultInfo(files = depset([ctx.file.src]), runfiles = ctx.runfiles(files = [ctx.file.src]))]

described_data = rule(
    implementation = _described_data,
    attrs = {
        "src": attr.label(allow_single_file = True, mandatory = True),
        "_aspect_rule_hints": attr.label_list(default = [":data_describer"]),
    },
)
