# Markery Help

Markery is for marking up tracks before a show. You import a track, set its beat grid, mark where things happen, and send that to grandMA3, Reaper or a table, with timecode to match.

![A track with its stems, sections and markers](images/track.png)

## Getting started

1. Choose **File > New Project…** and say where to keep it.
2. Drop a track on the window, or a folder of its stems, and click **Import**.
3. Choose **Markers > Find Tempo and Key**. Lines appear over the track: play it to check they're on the beat, then click **Use**.
4. Press **S** where each part of the track starts, and type its name.
5. Press **Space** to play, and **M** when something happens that you want a cue for.
6. Export it from the **File** menu.

Anything you do can be undone with **Edit > Undo**.

### Updating Markery

Choose **Markery > Check for Updates…**. It shows what's new, then downloads the update and opens Markery again. It also looks each time it opens. You can change that in **Markery > Settings…**.

It never looks by itself while a track is playing or in show mode, and it doesn't install anything until you click to.

## Projects

A project is one file on your Mac, ending in `.markery`. Changes are saved as you make them, so there's nothing to save yourself.

You can keep a project in Dropbox, Google Drive or on a shared drive, and more than one person can have it open. If two people change the same thing, the later change is the one you see.

Audio is copied into the project when you import it, and video is linked to where it is. You can choose for each file. If a linked file goes missing, the stem says so, and nothing is removed. Copies are named after their tracks, in a folder for each, so you can tell what's uploading if the project is in Dropbox or Google Drive.

### Media

**File > Media Manager** (⇧⌘M) lists all the files the project plays: which tracks they're in, their sizes, and whether they're in the project, linked, not downloaded yet, or missing.

To give somebody the whole project, or take it to another Mac, click **Copy All In…** to copy the linked files into it. Right-click a file to copy only that one, or to show it in Finder.

If files have moved, click **Look in a Folder…** and choose somewhere they might be: it looks in the folders inside too. For one file, right-click it and choose **Find File…**. Only the same file will do. One that has changed is a [new version](#new-versions-of-a-track).

## Tracks and lists

A track is one piece of music and its timeline. What plays in it are its stems: the main mix, the instruments, or a video.

The tracks are on the left, in lists. Double-click a track or list to rename it, or right-click it for the rest.

**New Track** adds one with nothing in it, to mark up before you have the audio. It's five minutes long, or more if it needs to be, and plays in silence with its timecode. Drop the audio on it when it comes.

**New List** makes another list, such as a set list for one night. Drag tracks to put them in order. Right-click a track and choose **Add to List** to have it in more than one: it's the same track in each, so a marker you add in one is in the others.

Removing a list leaves its tracks in the project.

## Importing

Drop files on the window, or choose **File > Import…** (⌘I) and where they're coming from: files, [Reaper](#reaper), [grandMA3](#grandma3), [CuePilot](#from-cuepilot) or [another project](#from-another-project). It opens at the one you used last.

**Files** takes WAV, AIFF, FLAC, MP3 and M4A, and video, along with Reaper projects, CuePilot's `.cue` files and tables of markers.

Before anything is added, you see what it will do:

- Files named after instruments become one track's stems, named and coloured to match. Others are a track each, with the file as its **Main**. **Make One Track** and **Split** change it, if it's wrong.
- **Copy** keeps the file in the project. **Link** uses it from where it is.
- **Starts at** is the track's timecode. It's filled in if the file says: from LTC on one of its channels, a video's timecode, or the time a recorder or DAW writes in a WAV. Leave it empty if you don't know yet.
- **Split into stems** starts splitting the track once it's imported.
- **Normalise** trims each track so its loudest moment is at 0 dB. A track's stems all get the same trim, worked out from its **Main** or from all of them together, so the balance between them stays as it was. Stems that Markery splits a file into get that file's trim.
- A file with timecode on one of its channels becomes two stems: the timecode, and the sound. That's how recorders and OBS make them, and a bounce with the track on the left and LTC on the right. The timecode isn't played until you [send it somewhere](#timecode).
- Recordings of 20 minutes or more are taken for [a whole show](#recordings-of-a-whole-show), and linked.

### From another project

Choose **Another Project** in **File > Import…** to take tracks from one of your other projects, or drop its file on the window. The other project isn't changed.

1. Tick the tracks you want. Each is a new track, or choose one of this project's to put its parts in.
2. Choose what to take: stems, markers, sections, beat grid, lyrics and notes. Stems only come with a new track.
3. Lanes with markers in the tracks you've ticked come too. Untick one to leave its markers out, or tick another to have it empty.

Markers go in the lane with the same name here, which keeps its own colour and fades. Lanes that aren't here are added. Audio that's kept in the other project is copied, and linked files are linked.

A track that's here already keeps what it has, unless you turn on **Replace what's there**, and what's in both isn't added twice. It only has one beat grid, so that's replaced either way.

### From CuePilot

**CuePilot** in **File > Import…** reads the project that's open in CuePilot, with all its rundowns, and changes nothing in it. CuePilot has to be running, on this Mac or another on the same network, with **CueApp Server** on in its **Settings**, which needs a MINI, PRO or MAX project. With a SOLO project, use [a file](#from-a-cuepilot-file) instead. An expired project will do, as long as CuePilot still opens it.

1. Type the address of the computer it's on: the **Server IP** under **QR Code for CueApp**, in CuePilot's **Settings**. It's `127.0.0.1` for this Mac. If it has a PIN, you're asked for it.
2. Tick the tracks you want, or **All** for a whole rundown. Rundowns are often versions of one another, so look for the latest.
3. Untick any lanes you don't want, then choose **Import**, and look over what it will add.

- **Each rundown is a list**, and its tracks have their start timecodes, sections and lyrics.
- **Each mix is a lane.** A shot is a marker named after its camera and what it is, in the camera's colour, and lasts until the next. Its comment and the operator's notes are in the marker's note. A mix or a wipe is a fade in.
- **Each notify track is a lane** too.
- **The beat grid** is worked out from CuePilot's bars, which are rounded to frames. Markery uses the fewest tempos that stay within a frame of them.
- **Audio doesn't come with it.** Drop it on a track afterwards. Or import the audio first: a track with the same name gets CuePilot's cues.

Import again when something changes in CuePilot, and the tracks that came from it are updated. Shots that have moved are moved, and ones that have gone are taken out, even if you've changed them here. Markers of your own are left, and so are the cue numbers and fades you've given CuePilot's.

### From a CuePilot file

CuePilot doesn't have to be running if you've got a file from it. Drop it on the window:

- **A `.cue` file** has all of what it was exported from, the same as above, whether that's one item, a rundown or the whole project. Its audio comes too, if it's still where CuePilot had it on this Mac.
- **A CSV of one mix** has the shots and their times, and nothing else.

## Stems

Each stem has a level, mute (**M**) and solo (**S**) beside its waveform.

- Option-click a solo to solo only that stem. Do it again to go back.
- While anything's soloed, it says so beside the ruler. Click that to turn it off.
- Double-click a fader, or its level, to set it to 0 dB. That works for Main and the outputs too.
- Right-click a stem and choose **Normalise** to bring its loudest moment up to 0 dB. That sets its **Trim**, in the stem's details, and leaves the level where it is. Set the trim yourself to match one track to another.
- Right-click a stem and choose **Duplicate Stem** for another one just like it, such as to send it to other outputs or play it from a different place. Both play the same file, so it takes up no more space. Markers stay with the first.
- Click the arrow to collapse a stem to one line. Option-click it for all of them. A collapsed stem opens out while it's soloed, unless **View > Expand Stems When Soloed** is off.
- Click a stem's name to choose it, and Command-click or Shift-click for more. **View > Show Details** has which stem they are, their colour, level, outputs and file.
- Drag a stem by its name to move it up or down. A line shows where it will land.
- The up and down arrow beside the zoom slider makes all the stems taller or shorter. It catches on the usual height, half way.
- **Main** and its lanes stay at the top as you scroll through the others.

### Stem types

Right-click a stem and choose **Stem** to assign what it is: Kick, Vocals and so on, or **Main** for all of the music in one file. That sets its icon and colour, in all the project's tracks. Drums are grouped together, and a Timecode stem has a row at the top that shows the time it's sending.

If yours isn't there, choose **Stem > New Stem Type…**. It's for the whole project, and files with its name in theirs are given it when you import them.

### Channels

**Channels** in **View > Show Details** chooses what a stem plays of its file: stereo, the two swapped, both mixed to mono, or only one of them on both sides.

To have the channels apart, right-click the stem and choose **Split Channels**. If one has timecode on it, you get a Timecode stem and one with the sound. If not, you get a stem for each channel. They all use the same file, so nothing is copied.

### Splitting a track into stems

Right-click a stem and choose **Split into Stems…**, or use the **File** menu. Choose what you'd like: single drums, bass, guitar, keys, synths and vocals. **Other** is what's left of the song without them, such as strings, brass and effects, so that together they add up to it.

If you have the instrumental too, you can have the real vocal instead. Add the instrumental as a stem with that in its name, right-click **Main** and choose **Vocals from Instrumental**. Markery lines the two up and takes one from the other. The instrumental has to be of the same mix.

It's done on your Mac, without a connection, and takes a few minutes. You can carry on working. When it's finished, choose which to add. Those the track doesn't have are left out.

Drums, bass and vocals come out best. Listen to the others before you rely on them.

## Getting around

| To | Do this |
| --- | --- |
| Play or pause | Press **Space** |
| Go somewhere | Click the timeline |
| Scroll | Swipe sideways with two fingers |
| Zoom | Pinch, or hold **⌘** and scroll |
| See all of the track | Press **⌘0** |
| Go to the next or previous marker | Press **K** or **J** |
| Go to the next or previous section | Press **⇧K** or **⇧J** |
| Stop the timeline following the playhead | Press **F** |

### Loops

Press **L** to loop the markers or section you've chosen. With nothing chosen, it's the last loop, or the section you're in. Press **L** again to stop.

To loop any part, hold Shift and drag along the ruler. Drag the ends of a loop to change it.

### Panels and layouts

The tracks, marker list, notes, lyrics, details, versions, history, show view, waterfall and [grandMA3 page](#the-page-in-grandma3) are panels. Open and close them from the toolbar. Drag one by its heading to the left, right or bottom, or use the **⋯** menu in its heading.

For another screen, drag a panel right out of the window, or choose **Move to Its Own Window** in its menu. The menus and shortcuts work there too. Closing that window closes the panel, and it comes back in the same place. If the screen it was on isn't plugged in, it opens on one that is.

**View > Layouts** has some to choose from. **Save Layout…** in the same menu keeps the one you have now, with any windows of their own.

### During a show

**View > Open Show View** shows the track, its timecode, the section and what's next, with a countdown to it. The bigger the panel, the bigger it's drawn, so give it a window of its own on another screen and make that full screen. Cue stacks and drums aren't counted down to unless you choose them, from the button in its corner.

**View > Show Waterfall** runs down the page: a red line near the top is now, and what's coming is below it, moving up. The sections and each lane have a column. Scroll or pinch to see more or less of it at once.

Both can go to other screens on the network over NDI®. Turn them on in **NDI** in **Markery > Settings…**, and they're there to choose in anything that takes NDI, as **Markery Show View** and **Markery Waterfall**. They're 1080p, with the lanes and zoom chosen in the panels, which don't have to be open. There's a preview of each in the same place. NDI has to be installed on this Mac: [download NDI Tools](https://ndi.video/tools/), which is free.

**Playback > Show Mode** (⌃⌘L) stops anything in the project being changed, by you, a controller or another program. It still plays, goes where you click, and sends timecode and cues, and Main's level and the outputs can still be changed. It's only for this Mac, and stays on until you turn it off. It can't be turned on part way through an import, splitting stems or transcribing.

NDI® is a registered trademark of Vizrt NDI AB. There's more about it at [ndi.video](https://ndi.video).

## The beat grid

The grid is what markers and sections snap to, so it's worth getting right first.

**Find Tempo and Key** in the **Markers** menu listens to the track. A bar at the bottom shows what it found:

- **Half** and **Double**, if it's counting at the wrong speed.
- The arrows beside **Bar 1** move where the bars start. Option-click them for half a beat.
- The time signature and key.

To set it by hand, press **T** along to the music, or **B** to type a tempo at the playhead, which is where bar 1 starts. You can type it in **View > Show Details** too.

### When the tempo changes

Double-click the tempo row to add a change, and double-click one to edit it. **Ramp to the next tempo** speeds up or slows down steadily between the two.

Drag a tempo to move it. To stretch the grid instead, hold Option and drag a beat to where it should be.

If markers are on the grid already, **Move what's on the grid** takes them with it.

### Turn other music down

If you leave Spotify or Music playing while you work, Markery can turn it down while a track plays and back up when it stops. Turn that on in **Markery > Settings…**, under **General**, and choose how far down it goes. All the way down pauses it, and it plays again when the track stops. macOS asks you to allow it the first time.

If you change the other app's volume while it's down, Markery leaves it where you put it.

### Metronome

Press **C** to hear a click on each beat, higher at the start of a bar. **⇧C** counts in a bar before the track plays. Both are in the output button's panel too, with their level, the outputs they go to, and a count-in of two bars.

The count-in goes by the bars before the playhead, so the track comes in on the next beat. The playhead waits, and timecode and cues start when the track does. There's none when Markery is following timecode, or goes round a loop.

They need a beat grid. In a track with none, nothing clicks and it plays straight away.

### Snapping

What you drag snaps to beats, markers and sections. Hold Command to place it freely. Press **⌥S** to turn snapping off, or choose what it snaps to in **View > Snap To**.

## Markers

Markers go in lanes, such as one for each thing you're going to cue. Lanes are the project's, so all its tracks have the same ones.

- Press **M** to add a marker to the chosen lane, which is the chosen stem's if you've clicked one. A stem with no lane gets one. Or press **1** to **9** for the first nine lanes. It works while the track plays.
- Double-click a lane to add one there, and double-click a marker to edit it.
- Drag a marker to move it, or into another lane. The arrow keys move it by a frame, or ten with Shift.
- Drag across empty space to choose several. Shift-click adds one more.
- Press **Q** to put the chosen markers on the nearest lines of the grid you can see. **⇧Q** goes to the nearest beats and **⌥Q** to half beats, however far in you are. They're in **Snap to** too when you right-click a marker.
- A faint line goes up from each marker to its stem's waveform, to show which hit it's on. Where markers are close together, zoom in to see the lines.
- As the track plays, a marker lights up for a moment when the playhead passes it. So do its lane and its row in the marker list. They don't if **Reduce motion** is on in your Mac's settings.

Right-click a lane for its colour, and to link it to one of the track's stems. It then sits under that stem. In the project's other tracks it goes with the same type of stem, such as their snares, or the stem with the same name if it isn't one of those.

A track only shows the lanes it has markers in. The others are in the **Add Lane** menu, to show one at a time, or choose **View > Show Empty Lanes** for all of them.

Drag a lane by its name to move it, among the others or under any stem. That links it in the same way.

### Lane templates

If you start most projects with the same lanes, choose **Markers > Lane Templates > Save Lanes as a Template…** in one that has them. It keeps their names, colours, fades, stems, and MIDI and OSC cues, and leaves the markers out.

After that you can choose one as you make a project, or add it to one you have from the same menu. A lane the project already has stays as it is.

### Fades

A marker can fade in and out: a snare's flash, and how long it takes to go.

- Right-click a lane and choose **Fades…** for all its markers, or right-click a marker for its own. If you've chosen several, it's for all of them.
- Type a number of beats, or choose one. The fade goes with the tempo, so it changes if the track's BPM does, and suits each track that has the lane. For a length that stays the same, choose **Seconds** in the menu beside it.
- The markers on the timeline change as you type. A marker with nothing typed has its lane's.
- Fades are eased at both ends. Choose **Linear** for one speed all the way.
- The shape is drawn on the timeline. Click a marker and drag the dots at the ends of its fades to change them. They snap to parts of a beat, smaller ones as you zoom in, or hold Command to put them anywhere.
- Drag anything in a lane to the edge of the timeline, and the timeline moves along.

It comes up from the marker, stays up for the marker's length, then goes. If the next marker comes first, that one takes over. A section can fade in too: double-click it.

### Cue stacks and patterns

A lane holds either markers or a cue stack. A cue stack is for things that go on and off, and usually repeat, such as a kick, a bass line or keys. To make one, choose **New Cue Stack** in the **Add Lane** menu, or right-click a lane and choose **Cue Stack**.

1. Drag along an empty part of the lane to draw a hit, for as long as it's on. Drag its right-hand end to change that.
2. Click a hit, and a dashed line goes round its bar, with **Repeat** at the end. If the pattern is longer than a bar, drag with Shift held to choose hits in all of its bars.
3. Click **Repeat** to play the bar again, or drag it out as far as you want it.

Once it repeats, there's a button at its end to do the same: click it for once more, or drag it to make the pattern longer or shorter. You can press **R** instead of clicking **Repeat**.

- The numbers are cues, counted as they go: 1 is the first hit coming on, 2 is it going off, and 3 the next hit. Repeats have the same numbers as the first time round, and so do hits you give the same name. It's how the stack is numbered in grandMA3. Zoom in if there isn't room for them.
- To fade a hit, click it and drag the dots at its top corners: the left one for how it comes up, and the right one for how it goes. Both are inside the hit, so it has gone by its end. If you've chosen several, they all change. Right-click it and choose **Use Its Fades for the Lane** to have the rest the same.
- The first time round is the one you edit, and the paler repeats follow it. Dragging a hit in a repeat moves the same hit in all of them, and one you add to a repeat goes in them all.
- Drag a pattern by the bar along its top to move it.

Right-click a pattern for the rest:

- **Leave a Break Here** takes out the time round you clicked. What comes after still follows the first.
- **Repeat Again at Playhead** plays it once more from there, to be dragged out.
- **Pattern Length** is from a beat to 16 bars.
- **Turn Repeats into Separate Hits** lets you change them one at a time.

Repeats are counted in beats, so they stay on the grid if the tempo changes. They're exported as markers like any others.

### Curves

A lane can hold a curve: a line that goes up and down through the track, for a fader, or the size of something in After Effects. Choose **New Curve** in the **Add Lane** menu, or have one made from a stem.

- Double-click to add a point, and drag it to move it. **M** adds one at the playhead.
- Click a point for its handles, and drag them to bend the line. Hold Option to bend one side and leave the other.
- Hold Shift as you drag a point to keep it at the same level, or Command to put it anywhere without snapping.
- Drag across empty space to choose several. Right-click for **Smooth** and **Straight**.

The number beside the lane's name is how far up it is at the playhead.

To have one follow a synth or a voice, right-click its stem and choose **Curve from Volume and Pitch…**. Slide between **Volume** and **Pitch** for how much it goes by each, and between **Smooth** and **Detailed** for how closely. The line over the stem changes as you do. Click **Use**, then change any of it by hand.

Pitch works best on one note at a time, such as a lead, a bass or a voice. Chords are less sure.

A curve goes to After Effects as it is, and to Premiere and Reaper as straight lines close to it. It can be sent as it plays too: see [MIDI and OSC cues](#midi-and-osc-cues). In [grandMA3](#grandma3) it moves a sequence's Temp fader.

### Markers from a stem

Right-click a stem and choose **Markers from Transients…** to add a marker where each sound starts, such as each kick. Slide **Sensitivity** until the lines are on the ones you want, then click **Add**.

Fades can be worked out from the sound too: how fast each hit comes up, how long it holds and how it dies away. Choose **Same for All** for a drum, which gives the lane the middle one of them, or **One for Each** where they differ, such as chords. They're drawn over the stem before you add them.

Splitting a song can leave some of a drum's hits in the other stems. For a kick, a snare or a clap, tick **Missed Hits** to listen for them there: Markery looks for what sounds like the hits it has, and not like what's between them. The lines for those are dashed, and **Sensitivity** works on them too. In songs tried with hits taken out on purpose, it found about three in four, and about one in eight of what it found was something else, so look over the busy parts.

If Markery split the stem, you can tick **Move Sound** as well. **Add** then takes the missed hits out of the other stems and puts them in this one, along with their markers. The stems still add up to the same song, and undoing it puts them all back. Solo the stem afterwards: a hit that was buried in a busy part can bring a little of what was around it.

If the hits change pace, such as from every two beats to every beat, tick **Split by Pace** for a lane for each.

### The marker list

**View > Show Marker List** has all of the track's markers and sections. Search it, sort it, choose which lanes are in it from the button beside the search, or click one to go there. It follows along as the track plays, with a line where the playhead is.

![The marker list, open beside the track](images/markers.png)

## Sections

Sections are the parts of a track: intro, verse, chorus. Press **S** to start one at the playhead. Each lasts until the next, and they're numbered in order. If you have a trackpad, you feel a tap as you drag the playhead over the start of one.

Drag where one starts to move it. Double-click it to change its name, cue number or time, or to add a note. When you send the track to grandMA3, the sections can be its cue list.

**Markers > Find Sections** listens for where they start and works out what each one is. They're shown on the track before you use them, and **Fewer** and **More** change how many there are.

- Set the tempo first, as sections start on a bar.
- It goes by what comes in and drops out, drum fills, and chords and words that come round again. It does best with stems, and with the lyrics in. From one file with no lyrics it can't tell a verse from a chorus, so they're A, B and so on.
- **Use** puts them in place of any sections that are there. Undo brings those back.

## Lyrics

Markery can write down what's sung, with when. Choose **Markers > Transcribe Lyrics…**, right-click a stem to listen only to that, or tick **Transcribe the lyrics** when you import a track. It's all done on your Mac.

- It listens to the track's vocal stems if it has them, and otherwise to all of it. Under **Listen to** you can choose others. Splitting the track first can help.
- If you have the words, choose **I have the words, and only want them timed** and paste them in, a line at a time. Lines in square brackets, such as `[Chorus]`, are left out.
- The lines appear along the timeline as they're heard. You can change them once it's finished.
- They won't all be right: check them, above all where a voice is chopped up or has a lot of effects on it.

Two things can transcribe them, and you choose which under **Transcribed by**, there or in **Markery > Settings…**:

- **macOS** is the quicker one. It needs macOS 26 or later, and downloads a language the first time you use it.
- **Whisper** knows more languages, and works on macOS 15 too. It's a 574 MB download, once. You can delete it again in the settings.

Download what you need in the settings before you're somewhere without internet.

The lines are along the timeline, under the track's vocals if it has a stem of them, or else under the sections. Zoom in and each word is where it's sung. Click one to go there.

- Drag a line to move it, or either end of it to change how long it is.
- Option-drag a word to move only that word.
- To write them yourself, put the playhead where a line starts and click **Add Line** in the lyrics panel. Its words are spread along it, to drag to where they're sung.

**View > Show Lyrics** lists them, and follows along as the track plays. Double-click a line to change it. Words that are still there stay where they are, and new ones go between them.

## Notes

Press **N** to write a note at the playhead, or for the whole track. Notes show on the ruler. You can tick them off in **View > Show Notes** once they're done.

## Timecode

Each track has a time it starts at. Set it in **View > Show Details** with no stem chosen, or right-click the track and choose **Details**. It's also under the clock in the toolbar, with the frame rate for all of them: 24, 25, 29.97 drop or 30.

Timecode is sent whenever the track plays, in any of these ways:

- **LTC** plays on an output of your audio interface. Nothing else plays on that output, so it can't end up in the PA with the music.
- **MTC** goes to MIDI devices, and to other apps on your Mac as Markery Timecode.
- **Art-Net** goes over the network. Leave the address empty to send it to all of them.

If a track has a stem of LTC, it's shown as Timecode. Markery reads it, and offers its start as the track's.

### Following timecode

Markery can follow timecode from a console, another computer or a timecode player. Click the clock and choose **LTC**, **MTC** or **Art-Net** under **Follow**. For LTC, choose the input it comes in on too.

The project in front goes to the track that has that time, by the time it starts at, and plays along until the timecode stops. If the timecode is being wound, or runs at another speed, the playhead goes with it without playing.

What you're following isn't sent as well: while you follow MTC, Markery sends no MTC.

## Outputs

**Main** is the music. Its level is in the toolbar, and is the only one you need while a track plays: it stays as it is from track to track, and wherever Main goes. Click the speaker beside it to choose the device and outputs Main plays on.

**Send a Stem Elsewhere** gives a type of stem its own outputs and its own level, in all your projects. Clicks can go to the band, for example, and drums to another desk. They can be on another audio interface: Markery plays on several at once, and keeps them in time with the one Main is on. If one isn't connected, Markery says so and plays the rest.

A stem of timecode only plays if you send it somewhere, so that it doesn't end up in the PA. If one was imported before this and is muted, unmute it too.

To send one stem somewhere, whatever its type does, use the outputs under its name or in its details.

Different interfaces can take a little longer than each other to play. If two need to match exactly, set a delay on the quicker one.

### Setting up outputs

Each pair of outputs has:

- A name, such as PA, which is shown wherever you choose an output.
- **Also play**, for another pair's music as well as its own. Delay speakers can have what the PA has, with their own level and delay.
- Its level and a delay of up to a second. The distance beside it is how far sound goes in that time.
- An EQ with four points. Drag one across for its frequency, and up or down for its gain, or double-click it for 0 dB. Under the curve you can type them in, and set how narrow it is. The first and last are shelves, and can be bells.

These are kept on this Mac for each device, not in the project, as they go with the room. Timecode isn't changed by any of them, so a delay moves the music later but not the LTC.

## MIDI and OSC cues

Markers and sections can set off cues in other programs as the track plays, by MIDI or OSC.

1. Choose **Markers > MIDI and OSC Cues…**. Turn on **MIDI** or **OSC**, and choose where it goes. OSC needs an address and a port, such as `192.168.1.20:53000`. Put commas between them for more than one.
2. Choose what the sections and each lane send: a MIDI note, control change or program change, or an OSC message.
3. Click **Send Now** to try one, then **Save**.

Type `{number}` where the marker's cue number goes, and `{name}` for its name. `/cue/{number}/start` sends `/cue/5/start` for cue 5.

Double-click a marker or section to have it send something else. A MIDI note is held for as long as the marker is.

A [curve](#curves) is sent as it changes. Type `{value}` where it goes: 0 to 100 in OSC, such as `/fader/1 {value}`, and 0 to 127 in a MIDI control change.

Other apps on this Mac can listen to **Markery Cues** instead of a MIDI device. Where cues go is set on each Mac, and nothing is sent until you turn it on there. Moving the playhead past a marker doesn't send it.

## grandMA3

Markery keeps tracks the same as they are in grandMA3 through [MAson](https://github.com/garethnunns/MAson), a free plugin. Install it in grandMA3, start it, and turn on Create, Update and Delete in its window.

1. Choose **File > Sync with grandMA3…** and type the console's address. It's `127.0.0.1` for onPC on the same Mac.
2. Choose the timecode slot it follows.
3. Check what the track is called there. Markery guesses, and keeps the names in the project once you've synced. It says so if another track has the same name.
   - **Name** is for its timecode, its page and the sequence of its sections. It's the track's, with underscores for spaces and without what grandMA3 can't have.
   - **Short name** goes before the names of its lanes, as grandMA3 only has one sequence of each name. It's the track's initials: in Holding On, Kick is `HO_Kick`. If you clear it, lanes that are one cue are shared by all your tracks, and the rest start with the track's name.
   - **First sequence** is the number its sections get. Curves come straight after, and the other lanes start 11 later: with 1001, they're 1012 and up. Numbers that are taken are passed over.
   - **Page** is the number of its page. Each track has [one of its own](#the-page-in-grandma3) with its name, so leave it empty unless you want another.
4. Choose what each lane becomes. **A cue for each marker** gives the lane a sequence for this track. **Hits and offs**, for a [cue stack](#cue-stacks-and-patterns), gives it a sequence numbered as the lane is: a cue for each hit, and an Off cue after it that releases what's in the hit over its fade out. One that runs straight into the next has no Off. Hits keep their cues once they've been synced, so one you add in the middle gets the numbers after the last. This needs MAson 0.9.0 or later. **One cue, for all tracks** suits something that happens over and over, like a kick: each marker is a Top, which starts the same cue again. With a short name it's just **One cue**. A [curve](#curves) is **A Temp fader**: it gets a sequence with one cue, for you to put the look in. The sequence comes on as the curve leaves 0, goes as far up as the curve does, and is off again at 0. This needs MAson 0.10.0 or later.
5. Read what it will do, then click **Sync**.

Cues have the [fades](#fades) of their markers, and sections their fade in. If the track has lyrics, they can have a sequence of their own, with a cue for each line.

grandMA3 leaves some punctuation out of names, commas and question marks among it.

To bring tracks in, choose **grandMA3** in **File > Import…** and tick the timecodes you want. Nothing in grandMA3 changes. Each timecode is a track, with the timecode it starts at:

- The sequence with the timecode's own name becomes the sections. If there isn't one, its Marker track does.
- The other sequences it fires become lanes, with their cues' names, numbers and fades. One that Markery sent the lyrics as becomes lyrics again.
- A sequence with one cue is taken as something that's hit, so its markers have no names.
- A Temp or master fader that moves becomes a curve.
- If its sequences all start with the same capitals, such as `HO_Kick` and `HO_Snare`, that's taken as its short name and left out of the lanes' names.

A timecode goes into the track with the same name if there is one, or is a new track. You can change that before it's added.

### The page in grandMA3

Each track gets a page of executors in grandMA3, called what the track is. **View > Show grandMA3 Page** shows what goes where on it:

- Drag a tile to another executor. If there's one of the track's on it already, they change places. Click a tile to type the number instead, or to choose what its lane becomes.
- **Auto Assign** puts the sections on 201, lyrics on 202, curves from 301 and the other lanes from 101.
- Drag a tile to the bottom to leave it off the page. Its sequence still goes to grandMA3.
- Untick **Lyrics** if you don't want them in grandMA3. That's for all tracks on this Mac, and the same as in **File > Sync with grandMA3…**.
- The menu beside **Auto Assign** shows the other wings, up to 190.

Nothing changes in grandMA3 until you sync. Tiles light up as the track plays, and show the cue that's on or where the fader is.

With grandMA3 connected, anything else that's on the page is shown in grey. Markery never replaces it. If you move one of the track's sequences in grandMA3, syncing offers to bring that here. What its key and fader do goes with it when it's moved.

### Changes in both

Sync the track again after changing it in Markery, in grandMA3 or in both. Markery remembers how they were the last time, so it can tell which of them changed something. It lists what's different, with when it was last synced:

| It was | What happens |
| --- | --- |
| Changed in Markery | It's sent to grandMA3 |
| Changed in grandMA3 | It's brought to Markery |
| Changed in both | Nothing, until you choose which to keep |

Each can be sent, brought or left. What you leave is listed again next time. Changes of the same kind in a lane are together: click the arrow beside them to choose one at a time. To put something back as it was, choose the other way.

- It compares the times of markers, cues and sections, their names and fades, new ones and deleted ones, curves, where they are on the page, and the time the track starts at. Nothing else in grandMA3 is touched.
- Deleting a marker takes its event out of the timecode. Its cue stays in the sequence, as there may be looks in it.
- If a timecode in grandMA3 fires a sequence that isn't from Markery, it's offered as a new lane.
- Cue numbers stay with their markers, so one you add between 3 and 4 is 3.5. In a cue stack it goes after the last.
- Lyrics and the sections in the timecode's Marker track are only sent.
- What's brought to Markery is one step to undo.

### Macros that control Markery

grandMA3 can play Markery, change track and move around, from macros on the console. This needs MAson 0.8.0 or later.

1. Choose **File > Add Macros to grandMA3…** and type the console's address.
2. **Start at macro** is the number the first one goes at. If you leave it empty, they go in the first gap with room for them. A macro of yours is never replaced: if one's in the way, it says so.
3. Leave **Set up the OSC they use** on. It adds a line called Markery to the console's OSC settings, and has Markery listen to OSC.
4. Read what it will do, then click **Add**. Put the macros wherever you like in grandMA3.

Do it again if your Mac's address changes, or if you delete one. grandMA3 only sends OSC while its own network is connected, even to the same computer.

## Exporting

**File > Export…** (⇧⌘E) takes tracks to Reaper, CuePilot, Premiere, After Effects, a folder of stems or a table.

1. Choose where they're going on the left.
2. Tick the tracks. The one that's open is ticked already, and **All** ticks a whole list.
3. Under **Include** and **Lanes**, turn off what you don't want.
4. Click **Export…** and choose where to put it.

One track is a file, apart from stems, which are a folder. Several go in a new folder, with a file or a folder for each, and nothing that's there is replaced. Tracks with nothing to export are left out, and it says which. What you chose is there the next time.

Files that are copied into the project are copied again into a folder beside the export, so keep the two together.

## Reaper

**Reaper** in **File > Export…** makes a project with the track's stems, tempo, markers and sections. Lyrics are on a track called Lyrics, with an empty item for each line that shows its words. Each curve is the volume of an empty track with its name.

To keep a track the same here and in a project that's open in Reaper, choose **File > Sync with Reaper…** (⇧⌘R). Nothing has to be set up in Reaper, but it needs version 7.72 or later.

1. Open the project in Reaper, on the same Mac.
2. Check **Track starts at**, the timecode on Reaper's ruler where the track starts. It's worked out from the track's own timecode, and kept for next time. What's before the track or after it in Reaper is left alone.
3. Read what's different. What changed in Markery is sent, what changed in Reaper is brought here, and what changed in both is left until you choose.
4. Turn off any lanes you don't want synced, then click **Sync**.

- Sections are regions, and each lane is a lane in Reaper's ruler with the same name. It compares times, lengths, names, colours and lanes, along with what's new and deleted.
- The repeats of a pattern are sent, but can only be changed in Markery.
- The beat grid, lyrics and curves aren't synced, as changing the tempo in Reaper can move what's on its tracks. Export a project for those.
- It's one step to undo here, and one in Reaper.

To bring a project in, import its `.RPP` file as you would a track. If it's open in Reaper, choose **Reaper** in **File > Import…** instead. It takes the project as it is then, saved or not, and changes nothing in it.

## CuePilot

**CuePilot** in **File > Export…** makes one `.cue` file to import in CuePilot, with an item for each track. Lists you've ticked all of are its rundowns, and any other tracks go in the rundown of the first list they're in. To go the other way, see [From CuePilot](#from-cuepilot).

- **The beat grid** is its bars, with the sections as their parts. Verse 2 is a Verse, with its own name on its first bar. One that CuePilot has no part for is Other.
- **A lane is a notify track.** If all its markers start with a camera, such as CAM 3 or CAM 3 - Wide, it's a mix, with the rest of the name as the shot and the marker's note as its comment. A fade in is a mix rather than a cut.
- **Lyrics and the start timecode** go too. Without a beat grid, sections are a notify track.
- **Audio isn't in it**, and nor are curves. Add the audio in CuePilot.

## Stems for another program

**Stems** in **File > Export…** makes a folder with a WAV file for each of the track's stems. They all start where the track does, so put them all at the same place in your DAW and they line up. They're at the level of the files you imported: faders, mutes and normalising aren't included, and nor are videos.

To find the file a stem came from, right-click it and choose **Show in Finder**.

## Premiere and After Effects

**Premiere** and **After Effects** in **File > Export…** take the track's audio, video, sections, lyrics and the lanes you choose.

- **Premiere**: import the file it makes. The track is a sequence, with the sections on it. Each lane has a video track with a clear clip on, in the lane's colour, that has its markers and fades as they do. Replace the clip with a graphic of yours and it does the same. A curve is the clip's opacity. The lyrics are in a `.srt` file beside it: import that too, and drag it to the start of the sequence for captions.
- **After Effects**: in its own menus, choose File, Scripts and then Run Script File, then the script it makes. It adds a comp with the sections as its markers. Each lane is a null, with its markers and a slider called Level that follows its fades, or its curve, from 0 to 100. The lyrics are a text layer that changes with each line. Style it as you like: if you run a newer script, only its words change.

To have something in After Effects follow a lane, use its slider in an expression, such as this for an opacity:

```
thisComp.layer("Kick").effect("Level")("Slider")
```

After changing the track, export it again and run the new script in the same project. The nulls' own markers and keyframes are replaced, and what follows them still does. Markers you've added are left, and a null you've moved along stays moved.

## Tables

**Table** in **File > Export…** writes a CSV file, laid out like Reaper's, with times as you choose. End the name in `.tsv` for tabs instead of commas. Each line of the lyrics is a row too, with Lyrics as its lane.

You can import one too. Add it to a track that's there already, or make a new one.

## A cue sheet

**File > Print Cue Sheet…** (⌘P) lays out the track's sections, cues and notes on paper, with their timecodes and bars, for departments not running Markery. Choose which lanes are on it, and whether it's this track or all of the list. Each track starts a new page.

**Save PDF…** makes a file of it to send.

## Video

Drop a video on a track, or import one with its stems. It's linked where it is, unless you choose to copy it. **View > Show Video** shows it, in step with the playhead as you play, jump about or drag. The panel can have [a window of its own](#panels-and-layouts) on another screen. It starts where the track does, unless you change **Starts at** in **View > Show Details**.

If the track has several, such as the content and a previs, they're side by side, in sync with one another. Choose which from the menu above them, or double-click one to show only that, and again for all of them.

Its sound is a stem like any other, so it has its own level and mute.

### Smaller copies

A big video can have a smaller copy made to watch in Markery, and to send with the project. When you import it, choose **Copy at 1080p** or **Copy at 720p** beside it instead of **Link**. For one that's linked already, right-click it in **File > Media Manager**.

- You can carry on working while it's made. The video plays from where it is until then.
- Plain pictures take less room than busy ones. At 1080p it's often 20 to 45 MB a minute, and a video that's already smaller than that is copied as it is.
- The frames, the colours and the sound are kept, so timecode on one of its channels still works.
- The video it came from isn't touched, and undoing it goes back to that. **Premiere** and **After Effects** in **File > Export…** use the smaller copy, so keep the link if you're going to edit with it.

## New versions of a track

When a new mix or new stems arrive, drop them on the track. If the track has all of them already, by name or which stem they are, they're offered as a new version. **As a new version** in the import turns that on or off. For each file, choose the stem it's a new one of, or **New Stem**. Stems that haven't got a new file are kept as they were, unless you turn that off.

**View > Show Versions** lists them, the newest at the top.

- Click a version's speaker to hear it. It carries on playing from the same place, and nobody else's project changes. **Playback > Switch Version** goes back and forth between two.
- **Use** makes one the track's own, for everybody.
- Under **Compared with** is what's different: which stems have changed, then where in the track. Click a line to go there. It goes by how loud the music is from moment to moment, to the nearest few seconds, so a change that's no louder or quieter isn't found.
- If the start has moved, or a chorus has been added or cut, **Move Markers to Match** takes the markers, sections, tempos, notes and lyrics to where the same music is now.

Markers belong to the track, so they're the same in all its versions.

## Recordings of a whole show

A recording of a show stays in one piece, with the tracks marked along it. Each track then has its part of the recording as a version, to compare with the original.

1. Import the recording: the camera's video, the desk's audio and the timecode together. If they come up as a track each, click **Make One Track** and turn on **Show record**.
2. Files that weren't started together are lined up, by their timecode or by how they sound. **File > Line Up Recordings** does it again. To move one by hand, click its name and change **Starts at** in **View > Show Details**.
3. Choose **File > Split Show Record into Tracks…**. It finds the tracks by the timecode that ran for each, going by the start timecodes of the tracks in the project. If there's no timecode, add a section where each track starts and choose **Sections**.
4. Check the list and click **Split**. Tracks that are in the project get a new version, and the rest are added as new tracks.

Nothing is cut from the recording. Each track's part carries on into the next track, for as long as you choose, so you can see how one goes into the other.

- **Go between them**: press **G** in the show to go to the track that's playing, at the same moment, and **G** again to go back. A section's menu has it too.
- **Compare**: press **V** in a track to switch between the show and the original.
- **Split it again** after moving the sections, and the tracks' parts are put right.

If the desk recorded left and right to a file each, they're played on their own sides. **Side** and **Channels** in **View > Show Details** change that.

In After Effects, a file with timecode beside the sound comes in with all its channels, so turn the timecode down there.

## The history

All that's done to a project is kept, with who did it and when. **View > Show History** lists it. Search it, or choose **This Track** to see only what was done to the one on screen.

Click an entry to see the project as it was then. You can look round and play it, but not change it. **Return to Now** goes back.

- **Go Back to This** makes the project as it was. What's been done since stays in the history, so that can be undone too.
- **Go Back for This Track Only** leaves the other tracks alone.
- **Undo** undoes that one thing, whoever did it, and keeps what's been done since. It's crossed out then, and **Redo** does it again.

## Control by MIDI, OSC, Art-Net and sACN

Buttons on a MIDI controller, a lighting console or a tablet can work Markery. Choose **Markery > Settings…** and then **Control**. All of these are off until you turn them on there, and they work the project in front.

**MIDI**: click **Learn** beside what you want a button to do, then press the button. It can be a note, a control change or a program change. For **Main's Level**, move a fader or a knob that sends a control change. Other apps on your Mac can send to **Markery Control**.

**OSC**: choose whether to listen to this Mac only, or to the network too, and send to your Mac's address and the port shown. OSC has no password, so anyone on that network could send these.

| Address | What it does |
| --- | --- |
| `/markery/toggle` | Plays or pauses |
| `/markery/play`, `/markery/pause` | Plays, or pauses |
| `/markery/start` | Goes to the start |
| `/markery/loop` | Turns the loop on or off |
| `/markery/track/next`, `/markery/track/previous` | Goes to another track in the list |
| `/markery/section/next`, `/markery/section/previous` | Goes to another section |
| `/markery/marker/next`, `/markery/marker/previous` | Goes to another marker |
| `/markery/marker/add`, `/markery/section/add` | Adds one at the playhead |
| `/markery/lane/1` to `/markery/lane/9` | Adds a marker to that lane |
| `/markery/volume`, with a number from 0 to 1 | Moves Main's fader there. 0.91 is 0 dB. |
| `/markery/volume/db`, with a number up to 6 | Sets Main's level in dB |
| `/markery/volume/up`, `/markery/volume/down` | Turns Main up or down by 1 dB |
| `/markery/volume/mute` | Mutes Main, or unmutes it |
| `/markery/beat/next`, `/markery/beat/previous` | Goes to another beat, or a second on if there's no tempo |
| `/markery/bar/next`, `/markery/bar/previous` | Goes to another bar, or four seconds on |
| `/markery/zoom/in`, `/markery/zoom/out`, `/markery/zoom/fit` | Shows less of the track, more of it or all of it |
| `/markery/stem/1/volume`, with a number from 0 to 1 | Moves the first stem's fader there. They're counted down the track, without Main. |
| `/markery/stem/1/up`, `/markery/stem/1/down` | Turns it up or down by 1 dB |
| `/markery/stem/1/mute`, `/markery/stem/1/solo` | Mutes or solos it, or stops |
| `/markery/track`, with a name or number | Goes to that track. The number is its place in the list. |
| `/markery/section`, with a cue number or name | Goes to that section |
| `/markery/time`, with a number of seconds | Goes there |

A button that sends 1 when it's pressed and 0 when it's let go works once for each press.

**sACN or Art-Net**, from a lighting console: choose which, then the universe and the first channel. Each thing Markery can do then has its own channel, shown beside it in the list. Patch 32 dimmers there on the console. Taking one past half does what it says, once, and it has to come down before it works again. Art-Net counts universes from 0 and sACN from 1. With Art-Net, set the console to broadcast, or to send to your Mac's address.

Art-Net and sACN have no password either. Nothing here can remove anything.

## Light and dark

Markery is light or dark as your Mac is. To have it one or the other, choose it in **Markery > Settings…**.

## Remote control

Other apps and AI assistants on your Mac can read a project, play it and mark it up. They can't until you choose how much in **Markery > Settings…**, under **Remote Control**.

Other computers have a setting of their own there. A password is optional. If you set one, choose what they can still do without it, such as **Read and control**, and the rest needs the password.

[How to use it](https://github.com/garethnunns/Markery/blob/main/docs/api.md) has the commands.

An assistant sees what it asks for, so think about whose music and show it is first.

## Bugs and ideas

The first time you open a newer version, Markery shows what's new in it. **Help > What's New in Markery** shows it again.

**Help > Report a Bug…** and **Help > Suggest a Feature…** send what you type to Markery's page on GitHub. You don't need an account. **Sent with it** shows what goes too: Markery's version, your version of macOS and which Mac you have. If Markery closes unexpectedly, it opens again and asks if you'd like to report it, adding where in the code it happened. It doesn't open again by itself if it had only been open for a minute or so.

Reports are public, with your name if you give it, so leave out anything about a show that isn't. Nothing is sent until you click **Send**.

If you'd like a reply, email [support@generativenoise.com](mailto:support@generativenoise.com) instead. **Save Log…** makes a file to attach, with recent errors and crashes. It can have the names of your files in it, so it isn't sent with a report.

## Shortcuts

<!-- shortcuts -->

| Menu | Item | Keys |
| --- | --- | --- |
| File | New Project | **⌘N** |
| File | New Track | **⇧⌘N** |
| File | Open | **⌘O** |
| File | Import | **⌘I** |
| File | Media Manager | **⇧⌘M** |
| File | Export | **⇧⌘E** |
| File | Sync with Reaper | **⇧⌘R** |
| File | Sync with grandMA3 | **⇧⌘G** |
| File | Print Cue Sheet | **⌘P** |
| File | Close | **⌘W** |
| Markers | Add Marker | **M** |
| Markers | Edit Marker | **⌘E** |
| Markers | Next Marker | **K** |
| Markers | Previous Marker | **J** |
| Markers | Add Section | **S** |
| Markers | Next Section | **⇧K** |
| Markers | Previous Section | **⇧J** |
| Markers | Add Note | **N** |
| Markers | Tap Tempo | **T** |
| Markers | Set Tempo | **B** |
| Markers | Snap Markers to Grid | **Q** |
| Markers | Snap Markers to Beats | **⇧Q** |
| Markers | Snap Markers to Half Beats | **⌥Q** |
| Markers | Repeat as a Pattern | **R** |
| Markers | New Lane | **⇧⌘L** |
| View | Zoom In | **⌘+** |
| View | Zoom Out | **⌘-** |
| View | Zoom to Fit | **⌘0** |
| View | Snapping | **⌥S** |
| View | Follow Playhead | **F** |
| View | Show Tracks | **⌃⌘S** |
| View | Show Marker List | **⌥⌘M** |
| View | Show Notes | **⌥⌘N** |
| View | Show Lyrics | **⌥⌘L** |
| View | Show Details | **⌥⌘I** |
| View | Show Video | **⌥⌘V** |
| View | Open Show View | **⌥⌘P** |
| View | Show Waterfall | **⌃⌘W** |
| View | Show grandMA3 Page | **⌥⌘G** |
| View | Show Versions | **⌃⌘V** |
| View | Show History | **⌃⌘H** |
| Playback | Play | **Space** |
| Playback | Go to Start | **Return** |
| Playback | Loop | **L** |
| Playback | Metronome | **C** |
| Playback | Count In | **⇧C** |
| Playback | Show Mode | **⌃⌘L** |
| Playback | Switch Version | **V** |
| Playback | Go Between Show Record and Track | **G** |
| Help | Markery Help | **⌘?** |
<!-- end -->

The ones with no Command, Option or Control key type as normal while you're typing a name.
