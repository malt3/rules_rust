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
    links = packager.runfiles(ctx, result.by_name[ctx.attr.middle.label].handle)
    aliases = {link.path: link.target_file for link in links.symlinks.to_list()}
    root_aliases = {link.path: link.target_file for link in links.root_symlinks.to_list()}
    ok = (
        actual == expected and
        aliases == {"named_runtime.txt": ctx.file.runtime} and
        root_aliases == {"root_runtime.txt": ctx.file.runtime} and
        result.executable_group == subject.label and
        result.by_name[subject.label].do_not_merge
    )
    return [AnalysisTestResultInfo(success = ok, message = "expected protected executable, groups %s and runtime aliases; got groups %s, aliases %s, root aliases %s" % (expected, actual, aliases, root_aliases))]

membership_test = rule(
    implementation = _membership,
    analysis_test = True,
    attrs = {
        "subject": attr.label(aspects = [runfiles_groups_identity_aspect], mandatory = True),
        "direct": attr.label(default = ":direct.txt", allow_single_file = True),
        "runtime": attr.label(default = ":runtime.txt", allow_single_file = True),
        "middle": attr.label(default = ":middle"),
        "sibling": attr.label(default = ":sibling"),
        "sibling_data": attr.label(default = ":sibling.txt", allow_single_file = True),
    },
)

def _linked_data(ctx):
    return [DefaultInfo(files = depset(), runfiles = ctx.runfiles(
        symlinks = {"named_runtime.txt": ctx.file.src},
        root_symlinks = {"root_runtime.txt": ctx.file.src},
    ))]

linked_data = rule(
    implementation = _linked_data,
    attrs = {"src": attr.label(allow_single_file = True, mandatory = True)},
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
