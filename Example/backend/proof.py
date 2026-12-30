import time

import jwt  # pip install "pyjwt[crypto]"


# login_key: the private login key of the app, the PEM text the platform gave once.
def push_proof(user_id: str, app_id: str, login_key: str) -> str:
    claims = {"sub": user_id, "aud": app_id, "exp": int(time.time()) + 600}
    return jwt.encode(claims, login_key, algorithm="ES256")


# For the tests of the SDK: python3 proof.py <user> <app>, with the key in PUSH_LOGIN_KEY.
if __name__ == "__main__":
    import os
    import sys

    print(push_proof(sys.argv[1], sys.argv[2], os.environ["PUSH_LOGIN_KEY"]))
