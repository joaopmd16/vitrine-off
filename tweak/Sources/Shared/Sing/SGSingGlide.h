// The stem mode's shared tempo: what the engine plays, stretched in time with its key kept, by as much as SGSingEnginePace says. The
// next song comes in at the tempo of the one that plays, and the two go over to its own together. The stretch stands between the
// engine and the output for as long as the mode is on, at 1 nearly always: put in and taken out it costs its delay, about 0.1 s,
// once each. SGSingGlideOn on main; the render on the audio thread.
#import <AudioToolbox/AudioToolbox.h>
#import "SGSingEngine.h"

void SGSingGlideOn(SGSingEngine *engine, BOOL on);
// SGSingEngineRender, through the stretch while it is on and fits.
OSStatus SGSingGlideRender(SGSingEngine *engine, UInt32 frames, AudioBufferList *data, SGSingPull pull, void *context);
