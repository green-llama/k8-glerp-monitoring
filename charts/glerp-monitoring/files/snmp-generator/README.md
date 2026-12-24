# Regenerating files/snmp-idrac.yml

`snmp-idrac.yml` is generated; don't edit it by hand. To change what is collected, edit
`generator.yml` here and regenerate:

```bash
mkdir -p mibs
# Dell iDRAC MIB plus the three standard MIBs it imports (any copy of Dell's
# IDRAC-MIB-SMIv2 works; the LibreNMS repository keeps current ones):
for m in dell/IDRAC-MIB-SMIv2 SNMPv2-SMI SNMPv2-TC SNMPv2-CONF; do
  curl -sfL -o mibs/$(basename $m) https://raw.githubusercontent.com/librenms/librenms/master/mibs/$m
done
docker run --rm -v "$PWD:/opt:z" -w /opt -e MIBDIRS=/opt/mibs prom/snmp-generator:v0.31.0 generate
cp snmp.yml ../snmp-idrac.yml
```

Credentials stay as `${SNMP_USERNAME}`, `${SNMP_AUTH_PASSWORD}` and `${SNMP_PRIV_PASSWORD}`. The
exporter fills them in from its environment (`--config.expand-environment-variables`).
Protocols are SHA + AES-128: every iDRAC generation we run (7, 8 and 9) supports them.
