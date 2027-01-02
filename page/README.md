# The CurseForge page

- `body.html`: the words. `make.py` turns it into `description.html`, which is pasted into the editor's source code view
- `art.html` and `render.py`: the five pictures, drawn at 1672 pixels wide, then saved at 836: the page's column, and CurseForge refuses 850 or more
- `body-companion.html`, `comp.html` and `render2.py`: the same for the Companion (`python3 make.py -companion`)
- `clean.py`: cuts the screenshots and replaces other players' names. The raw screenshots stay out of this repository
