# PER-22014. pip vendors pkg_resources, without setuptools.package_index.
# The SBOM reference is not the distribution installed in the virtual environment.
def reviewed_image:
  {
    "opal-client": "7d3f9db964c65d2f98ee4c4feb4a4ccf71db053a57345273500ca0254fbaa90e",
    "opal-server": "277553622adf3c5667242d0bff4d0f2a5a3bbc4d7723dbae541538d78df1e7bb"
  }[$name] as $pin |
  $pin != null and .ArtifactName == ("docker.io/permitio/" + $name + ":0.10.0@sha256:" + $pin);

def vendored_reference($result):
  . as $finding |
  "pkg:pypi/setuptools@70.3.0" as $ref |
  "opt/venv/lib/python3.14/site-packages/" as $site |
  $result.Target == "Python" and $result.Type == "python-pkg" and $result.Class == "lang-pkgs" and
  .VulnerabilityID == "CVE-2025-47273" and .Severity == "HIGH" and .DataSource.ID == "ghsa" and
  .PkgName == "setuptools" and .PkgID == "setuptools@70.3.0" and .PkgPath == null and
  .InstalledVersion == "70.3.0" and .FixedVersion == "78.1.1" and
  .PkgIdentifier.PURL == $ref and .PkgIdentifier.BOMRef == $ref and
  ((.Layer.Digest // "") | test("^sha256:[0-9a-f]{64}$")) and
  ([$result.Packages[]? | select(.Name == "pip" or .Name == "setuptools")] as $packages |
    ($packages | length) == 3 and
    all($packages[]; .Layer.Digest == $finding.Layer.Digest) and
    any($packages[]; .Name == "pip" and .Version == "26.3.1" and
      .FilePath == ($site + "pip-26.3.1.dist-info/METADATA")) and
    any($packages[]; .Name == "setuptools" and .Version == "84.2.1" and
      .FilePath == ($site + "setuptools-84.2.1.dist-info/METADATA")) and
    any($packages[]; .Name == "setuptools" and .Version == "70.3.0" and .FilePath == null and
      .Identifier == $finding.PkgIdentifier));

(reviewed_image and
  ([.Results[].Vulnerabilities[]? | select(.VulnerabilityID == "CVE-2025-47273")] | length) == 1
) as $eligible |
(if $today < $expires then "accepted" else "expired" end) as $review |
.Results[] as $result |
$result.Vulnerabilities[]? |
[$name, .PkgName, .VulnerabilityID, .Severity, .InstalledVersion,
  (if $eligible and vendored_reference($result) then $review else "blocking" end)] | @tsv
