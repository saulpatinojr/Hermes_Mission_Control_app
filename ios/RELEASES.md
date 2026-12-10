# Mission Control — TestFlight releases

Builds are archived and uploaded to TestFlight by the iOS workflow
(build number = the Actions run number).

Release triggers:

- Pushing to the `release-testflight` branch runs the full release
  (both apps) once the unsigned build-and-test job passes.
- A manual workflow dispatch can target a single app instead.
