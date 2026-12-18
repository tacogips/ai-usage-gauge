"""Independent integer scan conversion for the three frozen 36 point paths.

Only line segments, monotone cubics and symmetric arch cubics occur in this
artwork. Coordinates use 256 units per pixel, with 64 units per sample.
"""
import re


def read_path(source, name):
    body = source.split("fn " + name.lower() + "_art()", 1)[1].split("let mut pix", 1)[0]
    path = []
    for op, args in re.findall(r"p\.(\w+)\(([^)]*)\);", body):
        coords = [float(v.strip()) * 256 for v in args.split(",") if v.strip()]
        if not all(n.is_integer() and 0 <= n <= 36 * 256 for n in coords):
            raise ValueError("unexpected coordinates")
        points = list(zip(map(int, coords[::2]), map(int, coords[1::2])))
        if len(points) != {"move_to": 1, "line_to": 1, "cubic_to": 3, "close": 0}[op]:
            raise ValueError("unexpected path command")
        if op == "move_to":
            origin = current = points[0]
        else:
            path.append([current] + (points or [origin]))
            current = path[-1][-1]
    if not path or current != origin:
        raise ValueError("expected a closed path")
    return path


def point(curve, i, n):
    # Bernstein weights are exact for all dyadic samples.
    r = n - i
    w = (r**3, 3*i*r*r, 3*r*i*i, i**3)
    return tuple(sum(a*b for a,b in zip(axis, w)) // n**3 for axis in zip(*curve))


def segments(curve):
    if len(curve) == 2:
        yield curve
        return
    if curve[0][1] == curve[3][1] and curve[1][1] == curve[2][1]:
        a,b,c,d = curve
        mid = point(curve, 1, 2)
        def avg(p,q):
            return tuple((x+y)//2 for x,y in zip(p,q))
        bc = avg(b,c)
        ab, cd = avg(a,b), avg(c,d)
        yield from segments([a,ab,avg(ab,bc),mid])
        yield from segments([mid,avg(bc,cd),cd,d])
        return
    # Bound deviation from the chord at 1/3 and 2/3. Use the pinned
    # scan converter's scale for its power-of-two subdivision buckets.
    errors = []
    for a,b,c,d in zip(*curve):
        residuals = (8*a-15*b+6*c+d, a+6*b-15*c+8*d)
        errors.append(max(abs(v*19//512) for v in residuals))
    lo,hi = sorted(errors)
    roughness = (hi + lo//2 + 16)//32
    n = 2 << (roughness.bit_length()//2)
    knots = [point(curve,i,n) for i in range(n+1)]
    yield from zip(knots, knots[1:])


def rasterize(path):
    rows = [[] for _ in range(144)]
    for curve in path:
        for start,end in segments(curve):
            (x,y),(u,v) = sorted((start,end), key=lambda p:p[1])
            if y == v:
                continue
            slope = (abs(u-x)*65536//(v-y)) * (1 if u >= x else -1)
            first = (y+32)//64
            intercept = (x + (slope*(first*64+32-y)//65536))*1024
            for j in range(first,(v+32)//64):
                edge = (intercept + slope*(j-first) + 32768)//65536
                rows[j].append((edge,1 if start[1] < end[1] else -1))
    alpha = [0]*1296
    for y,edges in enumerate(rows):
        winding = 0
        for x,delta in sorted(edges):
            if not winding:
                left = x
            winding += delta
            if winding or left == x:
                continue
            for col in range(left//4, (x+3)//4):
                count = min(x, 4*col+4)-max(left, 4*col)
                alpha[(y//4)*36+col] += 16*count - int(count==4 and y%4==3)
        if winding:
            raise ValueError("unbalanced outline")
    return alpha
