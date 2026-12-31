# Render

Renders Remotion film packages on GitHub Actions: checks every shot, renders the chunks in parallel, and joins them into
one AV1 film. It is started from a page that runs only on the owner's computer.

Packages, chunks and films are private: they travel through a draft release and are encrypted when stored as artifacts.
The release and the run are deleted when the film has been collected.
