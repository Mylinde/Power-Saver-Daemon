PSD - Intelligent Power Saver Daemon
===========================================================

**Intelligent Power Saver Daemon** *(psd)*
----------------------------------------------

Is an advanced self-learning daemon that automatically switches between power profiles based on system workload and behavioral patterns.

The daemon:

  • Monitors CPU and I/O activity

  • **Learns workload patterns** and personalizes switching thresholds

  • Makes **trend-based predictions** about future load

  • **Adapts its learning frequency** based on prediction accuracy

  • **Survives reboots** with persistent state management

  • Switches dynamically between SAV, BAL, and PRF profiles

  • Runs on battery power only (auto-stops on AC)

  • **Integrates scx_p2dq scheduler 1.1.3** for adaptive kernel-level workload balancing

  • **Provides a native D-Bus bridge (`psd-dbus`)** compatible with `power-profiles-daemon` for seamless GNOME/KDE desktop integration, manual overrides, and application profile holds (`HoldProfile`)

Unlike simple heuristic approaches, **psd implements a self-correcting predictive system** that continuously improves its accuracy. The daemon need **zero-configuration** — it automatically optimizes for the specific system and usage patterns.

Key improvement: **Zero manual configuration needed**.

**For detailed information, see [README-POWER-SAVER-DAEMON.md](/README-POWER-SAVER-DAEMON.md).**
