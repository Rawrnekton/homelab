# Post-mortem: DNS and DHCP outage, 2026-12-30

| Field    | Value                                                         |
| -------- | ------------------------------------------------------------- |
| Duration | approximately 90 minutes, 08:06:54 to 09:36:50                |
| Affected | DNS and DHCP for the LAN, and all that needs DNS in `argo`    |
| Cause    | IP address conflict: the Pi-hole gave up its own IPv4 address |
| Fix      | Power cycle of the Pi-hole, then `noarp` on 2026-12-31        |
| Backups  | No backup lost. 10 Kopia maintenance jobs failed, then passed |
| Status   | Closed. The Pi-hole fix is active, see "Resolution"           |

All times are CET. Logs of the cluster and of `odysseus` are in UTC/GMT (CET
minus 1 hour).

## Summary

The Pi-hole did not crash. At 08:06:54, a phone on the LAN announced the address
of the Pi-hole (`192.168.2.2`) as its own. `dhcpcd` on the Pi-hole detected the
conflict, removed the address and the default route from `eth0`, and did not try
again. The host and `pihole-FTL` continued to run, but without an IPv4 address.
The power cycle at 09:36 configured the address again.

## Backups

**The backups are intact.** The nightly backups were complete before the outage
started.

| Check                               | Result                                             |
| ----------------------------------- | -------------------------------------------------- |
| Velero `daily`, 03:00               | Completed, 3281/3281 items, 0 errors               |
| Velero volume backups in `daily`    | 11 of 11 Completed                                 |
| Velero `sealed-secrets-keys`, 05:00 | Completed                                          |
| CNPG base backups, 03:00 to 04:00   | 6 of 6 completed                                   |
| CNPG WAL archive                    | Working again from 09:37, 0 WAL files wait         |
| Velero backup storage location      | Available                                          |
| Kopia repositories                  | 10 of 10 Ready, 2 successful maintenance runs each |
| Garage                              | Healthy, 0 blocks with errors                      |
| Last Garage scrub (2026-12-21)      | 0 corrupt blocks                                   |

### What the failed jobs in Grafana are

The failed jobs are `*-kopia-maintain-job-*`, one for each of the 10
repositories, started between 09:21 and 09:35. These jobs clean up the
repositories. They do not make backups. All failed with the same error:

```text
lookup garage.cindergla.de on 10.43.0.10:53: server misbehaving
```

The runs from 09:36 and from 10:37 were successful for all 10 repositories. The
failed Job objects are only history. Velero has kept 3 runs for each repository,
so the failed ones should go away after the next hourly run.

### What was at risk

- During the outage, authentik, immich and nextcloud could not archive WAL (88
  to 93 failed attempts each since the statistics started). PostgreSQL kept the
  files and archived them later. A loss of the cluster in this window would have
  lost up to 90 minutes of database changes.
- An outage at 03:00 would have made the nightly backups fail.

### What this check does not prove

No restore was done. Known gaps, already in the backlog: `copperforge` has no
database backup, and `minecraft` has no volume backup.

## Impact

- **DNS:** no answers from `192.168.2.2`. It is the only IPv4 DNS server of the
  nodes, so CoreDNS could not resolve external names or `*.cindergla.de`.
- **DHCP:** no new leases and no renewals. The lease time is 504 hours, so most
  devices kept their address.
- **zigbee2mqtt:** stopped at 09:31 because it could not resolve the name of the
  MQTT broker, then restarted.
- **Monitoring:** no gap in the `up` metric in Mimir, and Loki has logs for the
  full window. No alert was sent, because alerting is not set up yet.

## Timeline

| Time                 | Event                                                                                                                              |
| -------------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| 03:00 to 05:00       | All nightly backups complete                                                                                                       |
| 07:40 to 07:58       | Two devices repeat DHCP requests, as if the answers do not reach them                                                              |
| 07:58                | A Wi-Fi repeater gets a new lease (it possibly reconnected)                                                                        |
| 08:02                | The phone renews its DHCP lease                                                                                                    |
| 08:06:38 to :53      | The phone repeats its DNS queries every 3 seconds. The Pi-hole answers each one, but the answers apparently do not reach the phone |
| 08:06:54             | The MAC of the phone claims `192.168.2.2`. The Pi-hole drops the address                                                           |
| 08:06:55             | The Pi-hole checks the address, sees the claim again, and stops trying                                                             |
| 08:06:56             | FTL: `DHCP packet received on eth0 which has no address`                                                                           |
| 08:07:01             | First DNS timeout in CoreDNS                                                                                                       |
| approx. 09:00        | The router is power cycled two times, the second time with all cables unplugged (exact times not known)                            |
| 09:04 to 09:06       | `odysseus` loses the iSCSI connection to the NAS three times, `argo-3` one time, for some seconds each                             |
| 09:04                | Frequent undervoltage messages start on `odysseus`                                                                                 |
| 09:17:01             | Last log entry of the Pi-hole before the power cycle (hourly cron)                                                                 |
| 09:21 to 09:36       | The 10 Kopia maintenance jobs fail                                                                                                 |
| 09:26:06 to 09:34:14 | `odysseus` loses the NAS for 8 minutes (`No route to host`). `argo-3` keeps its connection                                         |
| approx. 09:36        | Power cycle of the Pi-hole                                                                                                         |
| 09:36:50             | Last DNS timeout in CoreDNS                                                                                                        |
| 09:37                | WAL archive works again                                                                                                            |
| 09:39                | All Kopia repositories have a successful maintenance run                                                                           |

The NAS is connected directly to the router, so the router power cycles
interrupted it. This does not fully explain the interruption at 09:26: `argo-3`
uses the same NAS and logged no connection error then. The cause of that
interruption is open.

After 120 seconds without the NAS, iSCSI returns errors to the file system.
There is no sign of damage: the ext4 error counters of the Garage disks did not
increase, the file systems are still writable, and Garage reports no block
errors.

The Pi-hole has no real-time clock. After the power cycle, its log starts again
at 09:17, the last saved time, until NTP corrects the clock.

## Root cause

From the journal of the Pi-hole (MAC address of the phone removed):

```text
08:06:54 dhcpcd: eth0: hardware address <phone> claims 192.168.2.2
08:06:54 dhcpcd: eth0: hardware address <phone> claims 192.168.2.2
08:06:54 dhcpcd: eth0: 10 second defence failed for 192.168.2.2
08:06:54 dhcpcd: eth0: deleting route to 192.168.2.0/24
08:06:54 dhcpcd: eth0: deleting default route via 192.168.2.1
08:06:54 dhcpcd: eth0: probing address 192.168.2.2/24
08:06:55 dhcpcd: eth0: hardware address <phone> claims 192.168.2.2
08:06:55 dhcpcd: eth0: DAD detected 192.168.2.2
```

`dhcpcd` defends its address against one claim. After a second claim within 10
seconds, it gives the address up. This is option (b) in
[RFC 5227, section 2.4](https://www.rfc-editor.org/rfc/rfc5227.html#section-2.4).
It is correct for a client, but not for the only DNS and DHCP server of the
network. For such a host, the RFC has option (c): never give the address up.

The DHCP range (`192.168.2.10` to `192.168.2.165`) was not the problem. The
conflict was in ARP, which has no authentication: any device on the LAN can
claim any address.

**Not known: why the phone claimed the address.** The phone is set to DHCP, and
it had a valid lease for a different address and used it. It was not restarted
before the conflict. The Wi-Fi problems just before the conflict make a Wi-Fi or
repeater fault possible, but there is no proof. The fix must thus be on the
Pi-hole and not on the phone.

**It is not the first conflict.** The journal has many claims for `192.168.2.2`
from the host `astero` in January and February 2025, and claims from other
devices. The Pi-hole kept its address each time, because the claims did not come
in quick succession.

### Causes that are ruled out

- Crash, reboot or hang of the Pi-hole: cron ran until 09:17, and the LEDs were
  on before the power cycle.
- Power or temperature of the Pi-hole: no throttling since boot, 31 °C.
- Full disk or memory: 9 % disk used, 1.6 GB memory available.
- Network cable: no `Link is Down` between 2026-10-19 and the power cycle.

## Other findings on odysseus

These did not cause the outage, but `odysseus` holds **all** backups.

1. **Undervoltage.** 75 events on 2026-12-30, 74 of them after 09:00, compared
   with 4 in the 13 days before. It continues after the outage (last seen
   10:56). The power supply or its cable is suspect.
2. **Old ext4 errors on the backup data disk** (`/dev/sda`, iSCSI from the NAS).
   22 errors between 2026-06-16 and 2026-07-15, none since. The file system
   state is `clean with errors`, and no `fsck` was done after them. The scrub of
   2026-12-21 found no damaged blocks.

## What went well and what did not

- Good: Velero, CNPG and Alloy recovered without manual work.
- Good: the Pi-hole keeps its journal across a reboot. Without it, the cause
  would be lost.
- Bad: there was no alert, and "Pi-hole not reachable" looked like "Pi-hole not
  running".
- Bad: one Raspberry Pi is a single point of failure for DNS and DHCP.

## Resolution

`noarp` was set for `eth0` in `/etc/dhcpcd.conf` on the Pi-hole, and `dhcpcd`
was restarted:

```text
interface eth0
        noarp
        static ip_address=192.168.2.2/24
```

With `noarp`, `dhcpcd` does not check the address at startup, and does not
register the code that drops it after a conflict.

- **Checked:** the source code of `dhcpcd` 8.1.2 (the installed version). After
  the restart, the address and the default route are in place, and DNS answers.
- **Not tested:** a simulated conflict, and a reboot with the new setting.
- **Disadvantage:** `dhcpcd` no longer logs or answers conflicts. In a real
  conflict, some clients can still reach the wrong device for a short time.

## Decisions

- **`noarp` is sufficient for now.** This was the first outage from such a
  conflict, so no more time goes into it.
- **The setting is not in Ansible.** It was made by hand, because the Pi-hole
  host will be rebuilt. A new installation does not have it.

## Actions

| Priority | Action                                                                                                            | Status          |
| -------- | ----------------------------------------------------------------------------------------------------------------- | --------------- |
| 1        | Pi-hole: stop `dhcpcd` from giving up the address, with `noarp` for `eth0`                                        | Done 2026-12-31 |
| 1        | `odysseus`: check and replace the power supply and cable                                                          | Open            |
| 2        | `odysseus`: stop Garage, unmount `/dev/sda`, run `fsck`, then start a Garage scrub                                | Open            |
| 2        | Alerting: probe DNS on `192.168.2.2` from `argus`, with a notification path that works without the Pi-hole        | Open            |
| 3        | Second DNS server, so that one host is not a single point of failure                                              | Open            |
| 3        | `astero`: check the IP settings. Repeater: check the log for 07:40 to 08:07                                       | Open            |
| 3        | NAS: move it from the router to the switch of `odysseus`, so that a router restart does not interrupt the storage | Open            |

## Open questions

1. Why did `odysseus` lose the NAS from 09:26 to 09:34, when `argo-3` did not?
2. Why did the phone claim `192.168.2.2`?
