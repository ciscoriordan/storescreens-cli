StoreScreens 4.2.0 adds `storescreens laurels`, with the laurel artwork used in Flex bundled into every installation. Run `storescreens laurels --print-template > laurels.yml`, edit the text, then run `storescreens laurels laurels.yml --output screenshots/laurels --render`. No source checkout is needed.

Layouts measure text, fit and center badge rows, and adapt to phone, tablet, and landscape canvases. Adjust each badge, its branches, and its text separately. Checked renders reject clipping and collisions before invoking Koubou and preserve previous PNGs when validation fails.

Koubou 0.21 or later is required for the laurel workflow and remains optional for simulator setup and capture. The release includes regression coverage for layout behavior, packaged resources, missing dependencies, and rendering from an isolated installation. The README and website include setup and positioning instructions.
