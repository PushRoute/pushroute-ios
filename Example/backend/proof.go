package main

import (
	"crypto/ecdsa"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"log"
	"os"
	"time"
)

// loginKey: the private login key of the app, the PEM text the platform gave once.
func pushProof(userID, appID, loginKey string) (string, error) {
	block, _ := pem.Decode([]byte(loginKey))
	if block == nil {
		return "", errors.New("the login key is not PEM")
	}
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return "", err
	}
	key, ok := parsed.(*ecdsa.PrivateKey)
	if !ok {
		return "", errors.New("the login key is not a P-256 key")
	}
	claims, err := json.Marshal(map[string]any{"sub": userID, "aud": appID, "exp": time.Now().Add(10 * time.Minute).Unix()})
	if err != nil {
		return "", err
	}
	encode := base64.RawURLEncoding.EncodeToString
	text := encode([]byte(`{"alg":"ES256","typ":"JWT"}`)) + "." + encode(claims)
	hash := sha256.Sum256([]byte(text))
	r, s, err := ecdsa.Sign(rand.Reader, key, hash[:])
	if err != nil {
		return "", err
	}
	signature := make([]byte, 64)
	r.FillBytes(signature[:32])
	s.FillBytes(signature[32:])
	return text + "." + encode(signature), nil
}

// For the tests of the SDK: go run proof.go <user> <app>, with the key in PUSH_LOGIN_KEY.
func main() {
	proof, err := pushProof(os.Args[1], os.Args[2], os.Getenv("PUSH_LOGIN_KEY"))
	if err != nil {
		log.Fatal(err)
	}
	fmt.Println(proof)
}
