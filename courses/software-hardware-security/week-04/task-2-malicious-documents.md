---
kind: assignment
order: 2
title: "Task 2: Identifying malicious documents"
navLabel: "Task 2 · Malicious documents"
summary: "Use static-analysis tools to distinguish suspicious PDF and Office documents."
estimatedMinutes: 120
points: 1
files:
  - id: task-2-document-samples
    label: maldocs_task1.zip
    path: assets/misc/malware/maldocs_task1.zip
    preview: false
---


We have a bunch of document files, and some of them might be something more than just documents. Without opening them (hopefully), could we identify the malicious ones from the clean ones?

One great paper about PDF and Office malware on a general level is [available here.](https://www.tandfonline.com/doi/full/10.1080/19393555.2020.1723747?scroll=top&needAccess=true)
Only available on the University Network (can be accessed [via VPN](https://www.oulu.fi/en/for-students/supporting-your-studies-and-contact-information-students/it-services-students/remote-desktops) or SSH tunnel).

There are various tools for doing analysis partially for you, and we are going to try out some of them.

Document files can be found in [maldocs_task1.zip](/course-assets/software-hardware-security/week-04/misc/malware/maldocs_task1.zip). Password is _infected_.

> **Warning**
> Do not extract the zip files directly into the Windows machine. Antivirus might flag and remove them, even though there are not really malicious files. They just look like and include some patterns malicious files could have.

### Used libraries

Most of the used libraries for tasks 2. and 3. can be installed with pacman and a Python virtual environment:

```console
sudo pacman -S --needed clamav yara python-pip git base-devel
python -m venv .venv
source .venv/bin/activate
pip install oletools eml-parser olefile
```

The system Python on modern distributions is marked as externally managed, so installing with pip directly is refused. Create a virtual environment instead, and activate it in each new shell (`source .venv/bin/activate`).

oledump, pdfid, pdf-parser Python scripts can be installed from GitHub using:

```console
git clone https://github.com/DidierStevens/DidierStevensSuite.git
```

### Getting started

When we face a suspicious file, what should we do first? The first thing we can do is to see _if someone has already wondered the same thing and has done the analysis already!_

Many anti-virus tools and other databases are signature-based - they might have an exact [signature hash](https://blog.gdatasoftware.com/2021/09/an-overview-of-malware-hashing-algorithms) or some other regular pattern database for detecting malware. Someone/something might have submitted the file to these places and classified it already.

Some tools/utilities for general analysis; do they exist already?

- [ClamAV](https://www.clamav.net/) - The biggest Open Source antivirus engine
- [VirusTotal](https://www.virustotal.com/gui/) - analyse URL, file, or search by hashes against many AV engines. CLI is available [here.](https://github.com/VirusTotal/vt-cli)
- [YARA](https://github.com/VirusTotal/yara) - the pattern matching Swiss knife, installed as the classic `yara` tool. It can be used as a CLI or as a Python library, powered by a list of rules. Its successor, [YARA-X](https://github.com/VirusTotal/yara-x), is also available.
- [Microsoft Defender Antivirus](https://learn.microsoft.com/en-us/defender-endpoint/microsoft-defender-antivirus-windows) - often underestimated, but possesses one of the largest signature and heuristic pattern databases among Windows-based endpoint protection engines. Not used directly in this lab, but notable for its scale. (Even [scary good at collecting samples](https://medium.com/sensorfu/how-my-application-ran-away-and-called-home-from-redmond-de7af081100d))

We could try to use ClamAV:

```console
sudo freshclam
clamscan <FILENAME>
```

`freshclam` updates the virus database. It is required before the first scan: with an
empty database `clamscan` reports `Infected files: 0` without scanning anything.

This will scan the file against ClamAV's current database.

A similar example with `yara`:

```console
yara -w  <Rules> <FILE>
```

To search with all predefined rules of yara. (See the package [here.](https://github.com/Yara-Rules/rules.git))

We could also try to use VirusTotal to see if there is already a report about some of our file(s). We could use the graphical Web interface or CLI tool for that.

_In the case of the CLI tool, we should calculate the hash (SHA256) of the file and search based on that at first - in general, uploading is quite a permanent thing and then the file is identified by everyone._
By searching with file hash, we can see if the file has been already submitted there.

By using the VirusTotal website or using API calls with `vt` or `vt-cli` packages we can search for example matches.

If you don't want to create an account for VirusTotal, you can use the following API key: _cc36b7771c0c738d7923b3209b6ae6c37a868e9412b3c2dd4109b10bda8f4f6e_. A key is required for the CLI, but a single key can make only 4 requests per minute.

A) **Have files been identified already? Do we find some malicious files based on these tools? Even if there are malicious files, why might they not appear there? What is the disadvantage of using signature-based identification?**

You can for example use tables to showcase your analysis results.

B) **What is the worst thing you can do with a suspicious Microsoft Office document? (Disabled by default)**

C) **Malicious PDF files are also common. How are they usually infecting the machine of the potential victim?**

D) Let's take a deeper look

Some tools for analysing PDF files are listed below. They attempt to identify some known patterns, which usually can be seen in malicious files, and rarely in clean files. You can install them by yourself; they are also available as normal packages in Kali.

- [pdfid](https://blog.didierstevens.com/programs/pdf-tools)
- [pdf-parser](https://blog.didierstevens.com/programs/pdf-tools/)

At first, ideally, we want to find some suspicious keywords from PDFs such as `/JavaScript`, `/OpenAction`, `/GoTo`, `/URI` and `/RichMedia`. PDF format is based on a specific structure with possible keyword elements.

Pdf-parser and pdfid are capable of doing that.
See `--help` of each tool for creating the correct command. Pdf-parser can print each section of the PDF file.

E.g. pdfid is simple to use at a basic level:

```console
python3 DidierStevensSuite/pdfid.py <FILENAME>
```

One of the PDF files is 'malicious'. What it attempts to do is not working in most PDF readers anymore.

Tools for analysing Microsoft Office documents (OLE2 format, also known as [Compound File Binary Format](https://en.wikipedia.org/wiki/Compound_File_Binary_Format)) are listed below.
Usually, these files end with the file extensions '.doc' or '.xls'.

- [oletools](https://github.com/decalage2/oletools) (set of different tools)
- [oledump](https://blog.didierstevens.com/programs/oledump-py/)

For example, the tool `olevba` from oletools can be used for analysing VBA macros from the document, and detecting some suspicious keywords:

```console
olevba <FILENAME>
.
.
.
.
+----------+--------------------+---------------------------------------------+
|Type      |Keyword             |Description                                  |
+----------+--------------------+---------------------------------------------+
|AutoExec  |AutoOpen            |Runs when the Word document is opened        |
|Suspicious|powershell          |May run PowerShell commands                  |
|Suspicious|EncodedCommand      |May run PowerShell commands                  |
|Suspicious|Base64 Strings      |Base64-encoded strings were detected, may be |
|          |                    |used to obfuscate strings (option --decode to|
|          |                    |see all)                                     |
|IOC       |calc.exe            |Executable file name                         |
|IOC       |wonderful.ps1       |Executable file name                         |
+----------+--------------------+---------------------------------------------+
```

One of the `.doc` files is 'malicious'.

**Which files might seem to do something abnormal? What do they attempt to do on a general level? Are they executing some code? Include code. Include also the suspicious keywords of the PDF.**

Note that these examples are not sophisticated malware. They are just demonstrating the basic actions. You can never fully trust the tools.
