# A job that does not report itself, wrapped so that each run is one report in Olympus (olympus-sdk#1728,
# scripts/reports/job_report.py). One reports-only agent for the memory jobs, enrolled by hand in
# ~/.config/atlas-agents/memory-jobs; without it, or with an olympus-sdk input that has no helper yet, the job runs
# as before. Linux only.
{
  config,
  lib,
  pkgs,
  inputs,
}:
stream: flags: command:
if !config.d.agentHost.jobs.memoryReports.enable then
  command
else
  "${pkgs.writeShellScript "report-${stream}" ''
    helper=${inputs.olympus-sdk}/scripts/reports/job_report.py
    if [ -f "$helper" ]; then
      exec ${pkgs.python3}/bin/python3 "$helper" --stream ${stream} \
        --config-dir "$HOME/.config/atlas-agents/memory-jobs" ${lib.escapeShellArgs flags} -- "$@"
    fi
    exec "$@"
  ''} ${command}"
