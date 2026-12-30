# pyGAM is not in nixpkgs. RatOS's beacon_adaptive_heat_soak extension uses it
# to fit its heat soak model (configuration/klippy/requirements.txt pins 0.12.0).
{
  lib,
  buildPythonPackage,
  fetchPypi,
  setuptools,
  numpy,
  scipy,
  progressbar2,
}:

buildPythonPackage rec {
  pname = "pygam";
  version = "0.12.0";
  pyproject = true;

  src = fetchPypi {
    inherit pname version;
    hash = "sha256-fAmN+/u3prn6ThpXk4DjsLhm/o+lb52FL/3q7P5W1eo=";
  };

  build-system = [ setuptools ];
  dependencies = [
    numpy
    scipy
    progressbar2
  ];

  # pyGAM 0.12.0 declares scipy < 1.17; nixpkgs 26.05 has 1.17.1. The Kalico
  # package's install check fits RatOS's model with this combination.
  pythonRelaxDeps = [ "scipy" ];

  # The test suite needs pandas and downloads data sets.
  doCheck = false;
  pythonImportsCheck = [ "pygam" ];

  meta = {
    description = "Generalized additive models in Python";
    homepage = "https://github.com/dswah/pyGAM";
    license = lib.licenses.asl20;
  };
}
