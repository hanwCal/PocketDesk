"""Generate a standalone Azure Run Command or sudo bash input using public data only."""
from pathlib import Path
import json


def provision(name, ssh_pub_key, cert_pem, remove=False, mobile_port=None):
    """Enroll or revoke one node. No untrusted text reaches shell syntax."""
    folder = Path(__file__).resolve().parent
    fields = [name, ssh_pub_key, cert_pem, bool(remove), (folder / "broker.py").read_text(), mobile_port]
    return ("#!/bin/bash\nset -eu\n/usr/bin/python3 -I - <<'PD_RELAY_INSTALL'\n"
            + (folder / "install.py").read_text()
            + "\ninstall(*json.loads(" + repr(json.dumps(fields)) + "))\nPD_RELAY_INSTALL\n")
