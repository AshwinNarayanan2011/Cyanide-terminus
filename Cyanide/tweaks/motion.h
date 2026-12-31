//
//  motion.h
//  Cyanide
//
//  Motion: the Home Screen icons move continuously. A native 64-bit
//  reimplementation of the 2012 Motion tweak by Johnny Corbett and Joel
//  Einbinder. Applied once; the animations then run in SpringBoard by
//  themselves, with no code of ours there, until they are turned off or
//  SpringBoard restarts.
//

#ifndef motion_h
#define motion_h

#import <Foundation/Foundation.h>
#import <stdbool.h>

typedef struct {
    bool rotation;
    bool scaling;
    bool skew;
    bool flip;
    bool jump;
    bool transparency;
    bool verticalWave;
    bool horizontalWave;
    bool simultaneous;
} MotionConfig;

// Both need an open SpringBoard session.
bool motion_apply_in_session(MotionConfig config);
bool motion_stop_in_session(void);
void motion_forget_remote_state(void);

#endif /* motion_h */
