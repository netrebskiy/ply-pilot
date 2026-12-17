The underlying goal behind every decision is summarized in 1 word -- Speed

# Speed
Does this feature make the process faster?
Is the feature fast?
Could this process be automated? Do we need it at all?
How can we make it faster?

# Design philosophy
Immediate feedback.
Everything is visualized.
What can be edited in bulk should be possible to edit in bulk.
Consistency is king.
Contextual ease of availability is queen.

The less user actions needed for the operation the better, including automating everything.


# Technical implementation details
Before implementing any feature ask:
Could this be done on GPU? If so, does it worth it?
If couldn't, then could it be multithreaded? Is it a fast tiny feature? If no - how can we make it fast?


# Instructions studio
The app should have different studios. Arrange studio and instructions studio.
The app currently has only an arrange studio.
Different studios could share some of the same panes, but in general they're custom-built for each studio.

## The workflow we're optimizing for

1. Bring the cad design into the app (currently done in arrange studio correctly)
2. Create the assembly steps in reverse (disassemble)
3. Arrange the steps.
4. Add overlays (arrows, trails, part ids callouts, sheets with parts highlights)

## Problems I have with other instruction apps
References: inventor presentation, solidworks composer, cadasio.
1. No versioning. The imported model is the final model. You need to recreate the instructions if considerable changes were made.
2. Difficult to add callouts, need to manually add sheets with and highlight parts, if arrangement changes, i need to manually change the sheets, and re-highlight everything.
3. Takes a lot of time to manually highlight the connecting joints
4. trails take a lot of time to add, and often make the image messy.
5. Instructions are bad visually by default, and I can never add 3 layer strip visual to the plywood edge parts correctly, in automated way.

## What the instructions studio should have:
There should be 2 main panes
1. Step 3d
2. Canvas

### Step 3d
Step 3d should have the same main movement controls we have in the arrange space, but also the blenders movement locking scheme gX will only allow for yz movement, etc. Same "w" mode selection. adapted "v" mode with only relevant commands. shift-g for selection control (v to inverse selection)
We should also be able to move the object in the direction of a normal, if we press n in translation mode.

In step 3d we should be able to create a new step, cycle between the previous and the next step, and reset a current step.

### Canvas
Canvas always shows all steps.
There should be the ability to add pages.
Pages are entirely unique, unlike sheets in arrange. They are rigidly structured, by default have a white background, ordered 1-n, and can contain steps within them. By default, canvas contains no pages.

Whenever a step is added to a page, the appropriate sheets with the new parts that were used in the step would be added, and the parts used would be highlighted. The sheets are added in the upper left corne, top to bottom row first, column second.

### We should be able to
1. Easy bulk edit to
  2. Modify part in any way.
  3. Change camera view
