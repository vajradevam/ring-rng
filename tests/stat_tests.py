"""NIST SP 800-22-style subset (monobit, block freq, runs, cusum, dft, serial,
approx entropy, matrix rank, autocorrelation) plus byte chi-square, byte-pair
chi-square and zlib ratio, on 1 Mbit sequences.

  python3 tests/stat_tests.py "label" file.bin ["label2" file2.bin ...]

Needs numpy + scipy. Get data with:  python3 host/ringrng.py bytes 2000000 -o out.bin
Not the full NIST STS: sanity checks, not a certification.
"""
import sys, math, zlib, numpy as np
from scipy.special import erfc, gammaincc
from scipy.stats import chi2, norm

def bits(b): return np.unpackbits(np.frombuffer(b, np.uint8))

def monobit(x):
    s = abs(2*int(x.sum()) - len(x)); return erfc(s/math.sqrt(2*len(x)))
def block_freq(x, M=128):
    N = len(x)//M; pi = x[:N*M].reshape(N, M).mean(1); return gammaincc(N/2, 2*M*((pi-.5)**2).sum())
def runs(x):
    n = len(x); pi = x.mean()
    if abs(pi-.5) >= 2/math.sqrt(n): return 0.0
    v = 1 + int((x[1:] != x[:-1]).sum())
    return erfc(abs(v-2*n*pi*(1-pi))/(2*math.sqrt(2*n)*pi*(1-pi)))
def cusum(x):
    s = np.cumsum(2*x.astype(np.int64)-1); n = len(x); z = np.abs(s).max()
    k1 = np.arange(int((-n/z+1)/4), int((n/z-1)/4)+1); k2 = np.arange(int((-n/z-3)/4), int((n/z-1)/4)+1)
    sq = math.sqrt(n)
    return 1 - norm.cdf((4*k1+1)*z/sq).__sub__(norm.cdf((4*k1-1)*z/sq)).sum() + norm.cdf((4*k2+3)*z/sq).__sub__(norm.cdf((4*k2+1)*z/sq)).sum()
def dft(x):
    n = len(x); m = np.abs(np.fft.fft(2.0*x-1))[:n//2]; T = math.sqrt(math.log(1/.05)*n)
    N0 = .95*n/2; N1 = (m < T).sum(); d = (N1-N0)/math.sqrt(n*.95*.05/4); return erfc(abs(d)/math.sqrt(2))
def _psi(x, m):
    if m == 0: return 0.0
    n = len(x); e = np.concatenate([x, x[:m-1]]); idx = np.zeros(n, np.int64)
    for i in range(m): idx = idx*2 + e[i:i+n]
    c = np.bincount(idx, minlength=2**m); return (2**m/n)*(c.astype(float)**2).sum() - n
def serial(x, m=5):
    a, b, c = _psi(x, m), _psi(x, m-1), _psi(x, m-2)
    return min(gammaincc(2**(m-2), (a-b)/2), gammaincc(2**(m-3), (a-2*b+c)/4))
def apen(x, m=5):
    n = len(x)
    def phi(m):
        e = np.concatenate([x, x[:m-1]]); idx = np.zeros(n, np.int64)
        for i in range(m): idx = idx*2 + e[i:i+n]
        c = np.bincount(idx, minlength=2**m)/n; c = c[c > 0]; return (c*np.log(c)).sum()
    ap = phi(m)-phi(m+1); return gammaincc(2**(m-1), n*(math.log(2)-ap))
def _rank(M):
    M = M.copy(); r = 0
    for c in range(32):
        p = [i for i in range(r, 32) if (M[i] >> c) & 1]
        if not p: continue
        M[r], M[p[0]] = M[p[0]], M[r]
        for i in range(32):
            if i != r and (M[i] >> c) & 1: M[i] ^= M[r]
        r += 1
    return r
def rank(x):
    N = len(x)//1024; w = np.packbits(x[:N*1024]).view('>u4').reshape(N, 32).astype(np.int64)
    f = [0, 0, 0]
    for k in range(N):
        r = _rank(list(w[k])); f[0 if r == 32 else 1 if r == 31 else 2] += 1
    p = [0.2888, 0.5776, 0.1336]; return gammaincc(1, sum((f[i]-N*p[i])**2/(N*p[i]) for i in range(3))/2)
def chi_bytes(b):
    c = np.bincount(np.frombuffer(b, np.uint8), minlength=256); e = len(b)/256
    return chi2.sf(((c-e)**2/e).sum(), 255)
def chi_pairs(b):
    a = np.frombuffer(b, np.uint8).astype(np.int64); idx = a[:-1]*256 + a[1:]
    c = np.bincount(idx, minlength=65536); e = len(idx)/65536; return chi2.sf(((c-e)**2/e).sum(), 65535)
def autocorr(x, lags=range(1, 65)):
    n = len(x); y = 2.0*x-1; ps = []
    for k in lags:
        z = (y[:-k]*y[k:]).sum()/math.sqrt(n-k); ps.append(erfc(abs(z)/math.sqrt(2)))
    # combine: KS-like uniformity of the p-values
    from scipy.stats import kstest; return kstest(ps, 'uniform').pvalue
def compress(b): return min(1.0, len(zlib.compress(b, 9))/len(b))

TESTS = [('monobit', monobit), ('block_freq', block_freq), ('runs', runs), ('cusum', cusum), ('dft', dft),
         ('serial m=5', serial), ('approx_entropy', apen), ('matrix_rank', rank), ('autocorr 1..64', autocorr)]

def run(name, path, seq_bits=1_000_000):
    raw = open(path, 'rb').read(); x = bits(raw)
    nseq = len(x)//seq_bits
    print(f"\n=== {name}: {len(raw)} bytes, {nseq} sequences of {seq_bits} bits ===")
    fails = 0
    for tname, f in TESTS:
        ps = [f(x[i*seq_bits:(i+1)*seq_bits]) for i in range(nseq)]
        npass = sum(p >= 0.01 for p in ps); fail = nseq and npass < nseq*0.9 if nseq >= 8 else npass < nseq
        fails += bool(fail)
        print(f"  {tname:16s} pass {npass}/{nseq}   min p={min(ps):.4f}  {'FAIL' if fail else 'ok'}")
    for tname, v in (('chi2 bytes', chi_bytes(raw)), ('chi2 byte pairs', chi_pairs(raw))):
        print(f"  {tname:16s} p={v:.4f}  {'FAIL' if v < 0.001 else 'ok'}"); fails += v < 0.001
    cr = compress(raw); print(f"  zlib ratio       {cr:.4f}  {'FAIL' if cr < .99 else 'ok'}"); fails += cr < .99
    return fails

if __name__ == '__main__':
    tot = 0
    for name, p in zip(sys.argv[1::2], sys.argv[2::2]): tot += run(name, p)
    print("\nTOTAL FAILED:", tot)
