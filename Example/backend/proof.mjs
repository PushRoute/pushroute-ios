import { sign } from "node:crypto";

// loginKey: the private login key of the app, the PEM text the platform gave once.
export function pushProof(userId, appId, loginKey) {
  const part = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
  const claims = { sub: userId, aud: appId, exp: Math.floor(Date.now() / 1000) + 600 };
  const text = part({ alg: "ES256", typ: "JWT" }) + "." + part(claims);
  const signature = sign("sha256", Buffer.from(text), { key: loginKey, dsaEncoding: "ieee-p1363" });
  return text + "." + signature.toString("base64url");
}

// For the tests of the SDK: node proof.mjs <user> <app>, with the key in PUSH_LOGIN_KEY.
if (process.argv.length === 4) console.log(pushProof(process.argv[2], process.argv[3], process.env.PUSH_LOGIN_KEY));
