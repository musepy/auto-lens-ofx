"""Generate a deterministic, attributed subset of the Lensfun database."""
import json
from pathlib import Path
import sys
import xml.etree.ElementTree as ET

MODELS = {"poly3": ["k1"], "poly5": ["k1", "k2"], "ptlens": ["a", "b", "c"]}
ALIASES = {
    "Tamron E 28-75mm F/2.8 Di III VXD G2 A063Z": "E 28-75mm F2.8 A063",
    "Sigma 16mm f/1.4 DC DN | Contemporary 017": "16mm F1.4 DC DN | Contemporary 017",
    "SIGMA 30mm f/1.4 DC DN | Contemporary C 016": "30mm F1.4 DC DN | Contemporary 016",
    "Sigma 56mm F1.4 DC DN | Contemporary 018": "56mm F1.4 DC DN | Contemporary 018",
}


def generate(db):
    profiles = []
    for file in sorted(db.glob("*.xml")):
        for lens in ET.parse(file).findall("lens"):
            if lens.findtext("type", "rectilinear") != "rectilinear":
                continue
            mounts = {x.text for x in lens.findall("mount")} & {"Sony E", "Nikon Z", "Leica L"}
            if not mounts:
                continue
            crop = float(lens.findtext("cropfactor", "0"))
            if not 0.95 <= crop <= 1.6:
                continue
            name = lens.findtext("model")
            dist, vig = {}, {}
            models = set()
            for row in lens.findall("calibration/distortion"):
                model = row.get("model")
                if model in MODELS:
                    models.add(model)
                    dist[float(row.get("focal"))] = [float(row.get(k, 0)) for k in MODELS[model]]
            if len(models) != 1:
                continue
            for row in lens.findall("calibration/vignetting"):
                if row.get("model") != "pa":
                    continue
                key = float(row.get("focal")), float(row.get("aperture"))
                distance = float(row.get("distance"))
                if key not in vig or distance > vig[key][0]:
                    vig[key] = distance, [float(row.get(k, 0)) for k in ("k1","k2","k3")]
            for mount in sorted(mounts):
                profiles.append(dict(name=name, exif=ALIASES.get(name,name), mount=mount,
                                     crop=crop, model=next(iter(models)),
                                     d=[[f,*v] for f,v in sorted(dist.items())],
                                     v=[[f,a,*v] for (f,a),(_,v) in sorted(vig.items())]))
    if len(profiles)<8:
        raise ValueError("Incomplete database")
    return profiles


if __name__ == "__main__":
    profiles = generate(Path(sys.argv[1]))
    Path("data/profiles.json").write_text(json.dumps(profiles,ensure_ascii=False,allow_nan=False,indent=None,separators=(',',':')).replace('},{"name":','},\n{"name":')+'\n')
    print(len(profiles), 'mount/profile entries,', sum(bool(x['v']) for x in profiles), 'with vignetting')
