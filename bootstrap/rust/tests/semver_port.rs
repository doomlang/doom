use std::process::Command;

#[test]
fn doom_semver_matches_bootstrap_comparator_and_ordering_rules() {
    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("semver.dm");
    let portable = dir.path().join("semver.dvm");
    std::fs::write(
        &source,
        r#"
        import { argBytes, byteLength } from "std/bytes";
        import { compareVersions, matchesRequirement } from "std/semver";
        function main(): i32 {
            const req = argBytes(0);
            const version = argBytes(1);
            const reference = argBytes(2);
            let result = compareVersions(&version, &reference) + 1;
            if (matchesRequirement(&req, 0, byteLength(req), &version, 0, byteLength(version))) {
                result = result + 4;
            }
            return result;
        }
    "#,
    )
    .unwrap();
    let doom = env!("CARGO_BIN_EXE_doom");
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let built = Command::new(doom)
        .arg("run")
        .arg(root.join("compiler/emit.dm"))
        .args(["--fuel", "100000000", "--", "emit"])
        .arg(&source)
        .arg("-o")
        .arg(&portable)
        .arg("--std-dir")
        .arg(root.join("std"))
        .output()
        .unwrap();
    assert!(built.status.success(), "{built:?}");
    let cases = [
        "*",
        "1",
        "1.x",
        "0.1.*",
        "^0.0.2",
        "^0.1",
        "~1.2",
        "~1.2.3",
        ">=1.2.3-alpha.2, <2",
        ">1.2",
        "<1.2",
        "<=1.2",
        "=1.2.3+ignored",
    ];
    let versions = [
        "0.0.2",
        "0.1.1",
        "1.2.2",
        "1.2.3-alpha.10",
        "1.2.3-alpha.2",
        "1.2.3",
        "1.2.3+01",
        "1.2.3+10",
        "1.3.0",
        "2.0.0",
    ];
    let reference = semver::Version::parse("1.2.3+01").unwrap();
    for req in cases {
        for version in versions {
            let rule = semver::VersionReq::parse(req).unwrap();
            let candidate = semver::Version::parse(version).unwrap();
            let expected =
                1 + candidate.cmp(&reference) as i32 + 4 * i32::from(rule.matches(&candidate));
            let run = Command::new(doom)
                .arg("run")
                .arg(&portable)
                .args(["--", req, version, "1.2.3+01"])
                .output()
                .unwrap();
            assert_eq!(
                run.status.code(),
                Some(expected),
                "{req} against {version}: {run:?}"
            );
        }
    }
}
