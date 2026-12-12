# Signature comparison at 5fcfe40

The approved rule R1 for src/crypto.k:180–185 is exact byte-string equality.
For every pair of valid slices of independently chosen lengths from 0 through
32, the result must equal the conjunction of equal lengths and pairwise equal
bytes. The assertion is `actual == equal`. Bounds, pointer and arithmetic
checks stay enabled. Any K indexing failure or unreachable path is an error.

The HS256 verifier at src/crypto.k:240 compares a decoded signature to a
32-byte digest. The bound includes all short lengths and the full digest.
Longer signatures, timing behavior, decoding and HMAC computation are outside R1.
