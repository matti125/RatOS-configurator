# The Klipper extensions a RatOS printer runs, as arguments for ./default.nix.
#
# On the Raspberry Pi OS image the configurator symlinks these into the Kalico
# checkout at run time (`ratos extensions register klipper ...`, list in
# configuration/scripts/ratos-common.sh, verify_registered_extensions). Here
# they are copied in at build time. Keep the two lists in step.
{
  # configuration/klippy of this repository
  ratosKlippy,
  # checkout of beacon3d/beacon_klipper
  beacon,
  # ../pygam
  pygam,
}:

{
  extras = [
    "${beacon}/beacon.py"
    # gcode_shell_command.py is left out: Kalico ships its own.
    "${ratosKlippy}/ratos.py"
    "${ratosKlippy}/ratos_homing.py"
    "${ratosKlippy}/ratos_dual_carriage_extras.py"
    "${ratosKlippy}/linear_movement_vibrations.py"
    "${ratosKlippy}/z_offset_probe.py"
    "${ratosKlippy}/resonance_generator.py"
    "${ratosKlippy}/fastconfig.py"
    "${ratosKlippy}/named_offsets.py"
    "${ratosKlippy}/beacon_mesh.py"
    "${ratosKlippy}/beacon_true_zero_correction.py"
    "${ratosKlippy}/beacon_user_z_offset.py"
    "${ratosKlippy}/beacon_adaptive_heat_soak.py"
    # Read by beacon_adaptive_heat_soak.py from its own directory.
    "${ratosKlippy}/beacon_adaptive_heat_soak_model_training.csv"
  ];

  kinematics = [
    "${ratosKlippy}/kinematics/ratos_hybrid_corexy.py"
  ];

  # configuration/klippy/requirements.txt: pygam and scipy. scipy is already
  # in the Kalico Python environment.
  extraPythonPackages = ps: [ (ps.callPackage pygam { }) ];
}
