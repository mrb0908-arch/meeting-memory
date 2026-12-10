# Sample meeting

`SampleMeeting.m4a` is a made-up two-minute meeting about a made-up recipe app. Three synthetic voices read the 19-line script in `Scripts/make-sample-meeting.py`. `SampleMeeting.json` holds that script with the time of each line. The tests and the app's self-test use both files. No real person was recorded.

## Where the voices come from

The speech comes from [CMU Flite](http://www.festvox.org/flite/) 2.2 and three of its built-in CMU ARCTIC voices:

| Speaker | Flite voice |
| --- | --- |
| Alex | `rms` |
| Jordan | `awb` |
| Priya | `slt` |

Carnegie Mellon University's Language Technologies Institute publishes Flite and these voices as free software. They can be used, changed and redistributed, including commercially, as long as the notice below is kept.

## Making it again

```sh
brew install flite
python3 -I Scripts/make-sample-meeting.py
```

Flite gives the same speech every time. Only a timestamp inside the `.m4a` header changes.

## Flite licence notice

```
                  Language Technologies Institute
                     Carnegie Mellon University
                      Copyright (c) 1999-2017
                        All Rights Reserved.

  Permission is hereby granted, free of charge, to use and distribute
  this software and its documentation without restriction, including
  without limitation the rights to use, copy, modify, merge, publish,
  distribute, sublicense, and/or sell copies of this work, and to
  permit persons to whom this work is furnished to do so, subject to
  the following conditions:
   1. The code must retain the above copyright notice, this list of
      conditions and the following disclaimer.
   2. Any modifications must be clearly marked as such.
   3. Original authors' names are not deleted.
   4. The authors' names are not used to endorse or promote products
      derived from this software without specific prior written
      permission.

  CARNEGIE MELLON UNIVERSITY AND THE CONTRIBUTORS TO THIS WORK
  DISCLAIM ALL WARRANTIES WITH REGARD TO THIS SOFTWARE, INCLUDING
  ALL IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS, IN NO EVENT
  SHALL CARNEGIE MELLON UNIVERSITY NOR THE CONTRIBUTORS BE LIABLE
  FOR ANY SPECIAL, INDIRECT OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN
  AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
  ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF
  THIS SOFTWARE.
```
