# Server hardware alerts from the iDRACs (SNMPv3)

glerp-monitoring 2.7.0 can watch the Dell servers' hardware through their iDRACs:
- overall status
- power supplies
- fans
- temperatures
- memory
- physical disks
- RAID volumes
- RAID controllers

Prometheus' `snmp_exporter` polls each iDRAC every minute over **SNMPv3 with authentication and encryption**, using a read-only user. Nothing is sent from the iDRACs (no traps), so no receiver has to listen for them. Install this on **one** cluster (production).

## What alerts

| Alert | When | Goes to |
|---|---|---|
| ServerHardwareCritical | overall status critical or non-recoverable, 5 min | **Telegram** + email + Karma |
| ServerHardwareDegraded | overall status non-critical, 30 min | email + Karma |
| ServerPowerSupplyProblem | a power supply not OK, 5 min | email + Karma |
| ServerDiskProblem | a physical disk not OK, 5 min | email + Karma |
| ServerVirtualDiskProblem | a RAID volume degraded or failed, 5 min (critical) | email + Karma |
| ServerStorageControllerProblem | RAID controller not OK, 10 min | email + Karma |
| ServerTemperatureProblem / ServerFanProblem / ServerMemoryProblem | part not OK, 10 min | email + Karma |
| IdracUnreachable | no SNMP answer for 15 min | email + Karma |

Dell reports status as 1 other, 2 unknown, 3 ok, 4 non-critical, 5 critical, 6 non-recoverable.

## 1. On each iDRAC (owner; one Change Management task for all four)

Do the same on all four iDRACs. iDRAC7 and 8 (R620, R730xd) and iDRAC9 (R740) have the same settings under slightly different menus.

1. **Create a dedicated user** (iDRAC Settings → Users → an empty slot):
   - Username: e.g. `snmp-monitor`; strong password. **iDRAC uses this one password for both SNMPv3 authentication and encryption**, so the Secret below carries the same value in both password keys.
   - Privilege: **Read Only**. On iDRAC9, also turn off IPMI LAN and serial-over-LAN for this user, and leave Redfish/web login off if the version allows it.
   - SNMPv3: **enabled**, authentication **SHA**, privacy **AES**.
2. **SNMP agent** (iDRAC Settings → Network → Services → SNMP Agent; on iDRAC7/8: Network → Services):
   - Enabled: yes
   - Protocol: **SNMPv3 only** (no v1/v2c, so no community string)
   - Port: 161
   - Leave SNMP traps off.
3. **Restricting who can query.** The iDRAC's *IP Range* setting (Network → Advanced, or IP Blocking) applies to **all** iDRAC access, web and SSH included, not only SNMP. Limiting it to the cluster nodes would lock admins out of the web interface. Set it at most to the subnet that holds both the cluster nodes and the admin workstation, or leave it off and rely on SNMPv3 credentials plus network segmentation. Record the choice in the change task.
4. Test from a cluster node (net-snmp tools):
   ```bash
   snmpget -v3 -l authPriv -u snmp-monitor -a SHA -A '<password>' -x AES -X '<password>' \
     <idrac-address> 1.3.6.1.4.1.674.10892.5.2.1.0     # globalSystemStatus: 3 = ok
   ```

`racadm` can do the same, but the numeric values of its SNMPv3 settings differ between iDRAC generations. Check them with `racadm help iDRAC.Users.SNMPv3AuthenticationType` before scripting.

## 2. Credentials Secret (production, glerp-monitoring namespace)

Store the password in Vault and sync it with an ExternalSecret, or create it once:

```bash
kubectl -n glerp-monitoring create secret generic idrac-snmp-credentials \
  --from-literal=SNMP_USERNAME=snmp-monitor \
  --from-literal=SNMP_AUTH_PASSWORD='<password>' \
  --from-literal=SNMP_PRIV_PASSWORD='<same password>'
```

Never put the credentials in values, cards or evidence files.

## 3. Chart values (production)

```yaml
snmpExporter:
  enabled: true
  targets:
    - {name: ds730-0, address: <idrac-address>}
    - {name: ds620-0, address: <idrac-address>}
    - {name: ds620-1, address: <idrac-address>}
    - {name: ds740-0, address: <idrac-address>}
```

`name` is the server's name; it appears in the alerts and in Telegram.

## 4. Check

```bash
kubectl -n glerp-monitoring port-forward svc/glerp-monitoring-snmp-exporter 9116 &
curl -s 'localhost:9116/snmp?target=<idrac-address>&module=dell_idrac&auth=idrac_v3' | grep globalSystemStatus
```

In Prometheus: `up{job="idrac-snmp"}` should be 1 for all four. `globalSystemStatus{job="idrac-snmp"}` should be 3.

To test the alert path end to end, use the iDRAC's own test event, or pull one power-supply cable in a maintenance window recorded in Change Management. That should raise ServerPowerSupplyProblem by email, and ServerHardwareCritical in Telegram only if the iDRAC rates it critical.

## Changing what is collected

The module (`files/snmp-idrac.yml`) is generated; see `files/snmp-generator/README.md`.

## How it was tested (2026-12-23)

- **Real Dell data:** recorded SNMP data from a PowerEdge R730xd and an iDRAC7 (LibreNMS test recordings) was replayed through an SNMPv3 simulator and scraped with this module. All parts came back with readable names, such as "PS1 Status" or "Disk 0 in Backplane 1 of Integrated RAID Controller 1".
- **Simulated failure:** a failed PS2 with overall status critical gave the expected values.
- **Rule unit tests:** `promtool test rules` checked that ServerHardwareCritical (paging), ServerPowerSupplyProblem and IdracUnreachable fire with the right labels and text, after their wait times.
